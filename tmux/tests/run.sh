#!/usr/bin/env bash
# Test suite for bin/cg-tmux. Uses a fake tmux that records its arguments;
# never starts a real tmux server.
#
#   tests/run.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
LAUNCH="$here/../bin/cg-tmux"
CONF="$(cd "$here/.." && pwd)/tmux.conf"

T=$(mktemp -d "${TMPDIR:-/tmp}/cg-tmux-test.XXXXXX")
trap 'rm -rf "$T"' EXIT

# The session running this suite (cg 2.0+, another Claude config folder, Warp)
# must not change what the launcher sees.
unset CG_WORKSPACE CLAUDE_CONFIG_DIR WARP_FOCUS_URL WARP_TERMINAL_SESSION_UUID WARP_CLIENT_VERSION WARP_CLI_AGENT_PROTOCOL_VERSION

pass=0 fail=0
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); printf 'FAIL: %s\n' "$*" >&2; }
expect() {
  local name=$1 want=$2; shift 2
  out=$("$@" 2>&1); local got=$?
  if [ "$got" -eq "$want" ]; then ok; else bad "$name: exit $got, want $want; output: $out"; fi
}
contains() { case "$out" in *"$2"*) ok ;; *) bad "$1: output lacks '$2'; output: $out" ;; esac; }
lacks()    { case "$out" in *"$2"*) bad "$1: output has '$2'; output: $out" ;; *) ok ;; esac; }

# The "agent": prints its arguments one per line, exits 7.
cat > "$T/agent" <<'A'
#!/bin/sh
for a in "$@"; do printf 'ARG[%s]\n' "$a"; done
exit 7
A
# The fake tmux: answers -V with FAKE_TMUX_VERSION (default 3.4), and
# show-environment on server FAKE_TMUX_SERVER (default cg) with FAKE_TMUX_GLOBAL
# (its global environment: a VAR=value or -VAR line; unset: no server); otherwise records its
# arguments one per line and exits 0.
cat > "$T/tmux" <<A
#!/bin/sh
if [ "\$1" = -V ]; then echo "tmux \${FAKE_TMUX_VERSION:-3.4}"; exit 0; fi
if [ "\$3" = show-environment ]; then
  [ -n "\${FAKE_TMUX_GLOBAL+x}" ] && [ "\$2" = "\${FAKE_TMUX_SERVER:-cg}" ] || { echo "no server running" >&2; exit 1; }
  printf '%s\n' "\$FAKE_TMUX_GLOBAL"; exit 0
fi
for a in "\$@"; do printf '%s\n' "\$a"; done > "$T/tmux.args"
exit 0
A
chmod +x "$T/agent" "$T/tmux"
mkdir -p "$T/my.work:space"

# --- usage ---
expect "no args" 2 "$LAUNCH"
contains "no args" "usage: cg-tmux launch --"
expect "no --" 2 "$LAUNCH" launch "$T/agent"
expect "no agent" 2 "$LAUNCH" launch --

# --- inside tmux: the agent runs directly, with its args and exit code ---
expect "inside tmux" 7 env TMUX=/tmp/x,1,0 CG_TMUX_BIN="$T/tmux" "$LAUNCH" launch -- "$T/agent" "a b" ""
contains "inside tmux" "ARG[a b]"
contains "inside tmux" "ARG[]"
[ ! -e "$T/tmux.args" ] && ok || bad "inside tmux: tmux must not be called"

# --- no tmux: warning, then the agent directly ---
expect "no tmux" 7 env -u TMUX CG_TMUX_ASSUME_TTY=1 CG_TMUX_BIN="$T/no-such-tmux" "$LAUNCH" launch -- "$T/agent" x
contains "no tmux" "tmux not found"
contains "no tmux" "ARG[x]"

# --- tmux present: new session with the bundled config, cwd and the agent ---
( cd "$T/my.work:space" && env -u TMUX CG_TMUX_ASSUME_TTY=1 CG_TMUX_BIN="$T/tmux" "$LAUNCH" launch -- "$T/agent" --resume "a b" )
got=$?
[ "$got" -eq 0 ] && ok || bad "tmux present: exit $got"
args=$(cat "$T/tmux.args" 2>/dev/null)
want_prefix=$(printf '%s\n' -L cg -f "$CONF" new-session -s)
case "$args" in "$want_prefix"*) ok ;; *) bad "tmux present: args start wrong (want the dedicated -L cg server): $args" ;; esac
name=$(sed -n 7p "$T/tmux.args")
case "$name" in agent-my-work-space-[0-9][0-9][0-9][0-9][0-9][0-9]-[0-9]*) ok ;; *) bad "session name '$name': want agent-my-work-space-HHMMSS-PID (no . or :)" ;; esac
tail_want=$(printf '%s\n' -c "$(cd "$T/my.work:space" && pwd)" -- "$T/agent" --resume "a b")
[ "$(sed -n '8,$p' "$T/tmux.args")" = "$tail_want" ] && ok || bad "tmux present: tail args: $(sed -n '8,$p' "$T/tmux.args")"

[ -z "$(grep -x -- -e "$T/tmux.args")" ] && ok || bad "CG_WORKSPACE unset: -e must not be passed: $args"

# --- CG_WORKSPACE (cg 2.0+): passed into the new session with -e ---
( cd "$T/my.work:space" && env -u TMUX CG_WORKSPACE="$T/the ws" CG_TMUX_ASSUME_TTY=1 CG_TMUX_BIN="$T/tmux" "$LAUNCH" launch -- "$T/agent" x )
tail_want=$(printf '%s\n' -e "CG_WORKSPACE=$T/the ws" -c "$(cd "$T/my.work:space" && pwd)" -- "$T/agent" x)
[ "$(sed -n '8,$p' "$T/tmux.args")" = "$tail_want" ] && ok || bad "CG_WORKSPACE set: tail args: $(sed -n '8,$p' "$T/tmux.args")"
# tmux before 3.2 has no new-session -e: the agent is started through env instead
( cd "$T/my.work:space" && env -u TMUX CG_WORKSPACE="$T/the ws" FAKE_TMUX_VERSION=3.1c CG_TMUX_ASSUME_TTY=1 CG_TMUX_BIN="$T/tmux" "$LAUNCH" launch -- "$T/agent" x )
tail_want=$(printf '%s\n' -c "$(cd "$T/my.work:space" && pwd)" -- env "CG_WORKSPACE=$T/the ws" "$T/agent" x)
[ "$(sed -n '8,$p' "$T/tmux.args")" = "$tail_want" ] && ok || bad "tmux 3.1: tail args: $(sed -n '8,$p' "$T/tmux.args")"
# a version tmux doesn't print as digits (a build from master) counts as new
( env -u TMUX CG_WORKSPACE=/w FAKE_TMUX_VERSION=master CG_TMUX_ASSUME_TTY=1 CG_TMUX_BIN="$T/tmux" "$LAUNCH" launch -- "$T/agent" )
[ "$(sed -n 8,9p "$T/tmux.args")" = "$(printf '%s\n' -e CG_WORKSPACE=/w)" ] && ok || bad "tmux master: want -e: $(cat "$T/tmux.args")"
# a value ending in ';' (tmux's command separator) is escaped
( env -u TMUX "CG_WORKSPACE=/w;" CG_TMUX_ASSUME_TTY=1 CG_TMUX_BIN="$T/tmux" "$LAUNCH" launch -- "$T/agent" )
[ "$(sed -n 9p "$T/tmux.args")" = 'CG_WORKSPACE=/w\;' ] && ok || bad "trailing ';': want it escaped: $(sed -n 9p "$T/tmux.args")"
# set but empty: nothing to pass
( env -u TMUX CG_WORKSPACE= CG_TMUX_ASSUME_TTY=1 CG_TMUX_BIN="$T/tmux" "$LAUNCH" launch -- "$T/agent" )
[ -z "$(grep -x -- -e "$T/tmux.args")" ] && ok || bad "CG_WORKSPACE empty: -e must not be passed: $(cat "$T/tmux.args")"

# --- CLAUDE_CONFIG_DIR: passed with -e like CG_WORKSPACE, after it ---
( cd "$T/my.work:space" && env -u TMUX CLAUDE_CONFIG_DIR="$T/seat a" CG_TMUX_ASSUME_TTY=1 CG_TMUX_BIN="$T/tmux" "$LAUNCH" launch -- "$T/agent" x )
tail_want=$(printf '%s\n' -e "CLAUDE_CONFIG_DIR=$T/seat a" -c "$(cd "$T/my.work:space" && pwd)" -- "$T/agent" x)
[ "$(sed -n '8,$p' "$T/tmux.args")" = "$tail_want" ] && ok || bad "CLAUDE_CONFIG_DIR set: tail args: $(sed -n '8,$p' "$T/tmux.args")"
( env -u TMUX CG_WORKSPACE=/w CLAUDE_CONFIG_DIR=/s CG_TMUX_ASSUME_TTY=1 CG_TMUX_BIN="$T/tmux" "$LAUNCH" launch -- "$T/agent" )
[ "$(sed -n 8,11p "$T/tmux.args")" = "$(printf '%s\n' -e CG_WORKSPACE=/w -e CLAUDE_CONFIG_DIR=/s)" ] && ok || bad "both set: want two -e: $(cat "$T/tmux.args")"
# its own value wins over the server's
( env -u TMUX CLAUDE_CONFIG_DIR=/s FAKE_TMUX_GLOBAL=CLAUDE_CONFIG_DIR=/other CG_TMUX_ASSUME_TTY=1 CG_TMUX_BIN="$T/tmux" "$LAUNCH" launch -- "$T/agent" )
[ "$(sed -n '8,$p' "$T/tmux.args")" = "$(printf '%s\n' -e CLAUDE_CONFIG_DIR=/s -c "$PWD" -- "$T/agent")" ] && ok || bad "server has another: tail args: $(sed -n '8,$p' "$T/tmux.args")"
# tmux before 3.2: both through env
( env -u TMUX CG_WORKSPACE=/w CLAUDE_CONFIG_DIR=/s FAKE_TMUX_VERSION=3.1c CG_TMUX_ASSUME_TTY=1 CG_TMUX_BIN="$T/tmux" "$LAUNCH" launch -- "$T/agent" x )
[ "$(sed -n '8,$p' "$T/tmux.args")" = "$(printf '%s\n' -c "$PWD" -- env CG_WORKSPACE=/w CLAUDE_CONFIG_DIR=/s "$T/agent" x)" ] && ok || bad "tmux 3.1, both: tail args: $(sed -n '8,$p' "$T/tmux.args")"
# a value ending in ';' is escaped
( env -u TMUX "CLAUDE_CONFIG_DIR=/s;" CG_TMUX_ASSUME_TTY=1 CG_TMUX_BIN="$T/tmux" "$LAUNCH" launch -- "$T/agent" )
[ "$(sed -n 9p "$T/tmux.args")" = 'CLAUDE_CONFIG_DIR=/s\;' ] && ok || bad "seat with trailing ';': want it escaped: $(sed -n 9p "$T/tmux.args")"
# unset, and the server has none (or no server runs, or the server marks it removed): nothing added
for g in unset "" "-CLAUDE_CONFIG_DIR" "CLAUDE_CONFIG_DIR_X=/y"; do
  if [ "$g" = unset ]; then
    ( env -u TMUX -u FAKE_TMUX_GLOBAL CG_TMUX_ASSUME_TTY=1 CG_TMUX_BIN="$T/tmux" "$LAUNCH" launch -- "$T/agent" x )
  else
    ( env -u TMUX FAKE_TMUX_GLOBAL="$g" CLAUDE_CONFIG_DIR= CG_TMUX_ASSUME_TTY=1 CG_TMUX_BIN="$T/tmux" "$LAUNCH" launch -- "$T/agent" x )
  fi
  [ "$(sed -n '8,$p' "$T/tmux.args")" = "$(printf '%s\n' -c "$PWD" -- "$T/agent" x)" ] && ok || bad "no seat, server '$g': tail args: $(sed -n '8,$p' "$T/tmux.args")"
done
# unset, but the server's global environment has one: the agent runs without it,
# and the session drops it for later windows (a second command after new-session)
( env -u TMUX FAKE_TMUX_GLOBAL=CLAUDE_CONFIG_DIR=/stray CG_TMUX_ASSUME_TTY=1 CG_TMUX_BIN="$T/tmux" "$LAUNCH" launch -- "$T/agent" x )
name=$(sed -n 7p "$T/tmux.args")
[ "$(sed -n '8,$p' "$T/tmux.args")" = "$(printf '%s\n' -c "$PWD" -- env -u CLAUDE_CONFIG_DIR "$T/agent" x ';' set-environment -t "=$name" -r CLAUDE_CONFIG_DIR)" ] && ok || bad "stray global seat: tail args: $(sed -n '8,$p' "$T/tmux.args")"
( env -u TMUX CG_WORKSPACE=/w FAKE_TMUX_VERSION=3.1c FAKE_TMUX_GLOBAL=CLAUDE_CONFIG_DIR=/stray CG_TMUX_ASSUME_TTY=1 CG_TMUX_BIN="$T/tmux" "$LAUNCH" launch -- "$T/agent" )
name=$(sed -n 7p "$T/tmux.args")
[ "$(sed -n '8,$p' "$T/tmux.args")" = "$(printf '%s\n' -c "$PWD" -- env -u CLAUDE_CONFIG_DIR CG_WORKSPACE=/w "$T/agent" ';' set-environment -t "=$name" -r CLAUDE_CONFIG_DIR)" ] && ok || bad "stray global seat, tmux 3.1: tail args: $(sed -n '8,$p' "$T/tmux.args")"
# the server asked is the one the session starts on
( env -u TMUX CG_TMUX_SOCKET=other FAKE_TMUX_SERVER=other FAKE_TMUX_GLOBAL=CLAUDE_CONFIG_DIR=/stray CG_TMUX_ASSUME_TTY=1 CG_TMUX_BIN="$T/tmux" "$LAUNCH" launch -- "$T/agent" )
[ "$(sed -n 2p "$T/tmux.args")|$(sed -n 11,12p "$T/tmux.args" | tr '\n' ' ')" = "other|env -u " ] && ok || bad "CG_TMUX_SOCKET=other: want the query on it: $(cat "$T/tmux.args")"

# --- two launches in the same second get different session names ---
n1=$( (env -u TMUX CG_TMUX_ASSUME_TTY=1 CG_TMUX_BIN="$T/tmux" "$LAUNCH" launch -- "$T/agent" >/dev/null; sed -n 7p "$T/tmux.args") )
n2=$( (env -u TMUX CG_TMUX_ASSUME_TTY=1 CG_TMUX_BIN="$T/tmux" "$LAUNCH" launch -- "$T/agent" >/dev/null; sed -n 7p "$T/tmux.args") )
[ "$n1" != "$n2" ] && ok || bad "same-second launches share the session name $n1"

# --- no terminal: the agent runs directly (tmux could not attach) ---
rm -f "$T/tmux.args"
expect "no tty" 7 env -u TMUX -u CG_TMUX_ASSUME_TTY CG_TMUX_BIN="$T/tmux" "$LAUNCH" launch -- "$T/agent" z </dev/null
contains "no tty" "ARG[z]"
[ ! -e "$T/tmux.args" ] && ok || bad "no tty: tmux must not be called"

# --- the bundled config parses (real tmux only, when installed) ---
if command -v tmux >/dev/null 2>&1; then
  sock="cg-tmux-test-$$"
  if tmux -L "$sock" -f "$CONF" new-session -d -s t 'sleep 60' 2>"$T/conf.err"; then
    ok
    [ "$(tmux -L "$sock" show -gv escape-time 2>/dev/null)" = 10 ] && ok || bad "tmux.conf: escape-time not applied"
    # a failing line doesn't fail new-session (tmux carries on); source-file reports it
    if tmux -L "$sock" source-file "$CONF" 2>"$T/conf.err" && [ ! -s "$T/conf.err" ]; then ok; else bad "tmux.conf has an error: $(head -1 "$T/conf.err")"; fi
    [ "$(tmux -L "$sock" show -gv set-titles 2>/dev/null)" = on ] && ok || bad "tmux.conf: set-titles not applied"
    [ "$(tmux -L "$sock" show -gv set-titles-string 2>/dev/null)" = '#T' ] && ok || bad "tmux.conf: set-titles-string not applied"
    if tmux -L "$sock" show -gwv allow-passthrough >/dev/null 2>&1; then
      ap=$(tmux -L "$sock" show -gwv allow-passthrough 2>/dev/null); want=on
      [ "$(tmux -L "$sock" display -p -t t '#{e|>=|f|0:#{s/[^0-9.]//:version},3.4}' 2>/dev/null)" = 1 ] && want=all
      [ "$ap" = "$want" ] && ok || bad "tmux.conf: allow-passthrough is '$ap', want '$want'"
    fi
  else
    bad "tmux.conf does not load: $(cat "$T/conf.err")"
  fi

  # CG_WORKSPACE reaches the agent in a session on a server that is already
  # running, whose environment doesn't have it (tmux copies only PATH and its
  # update-environment list from the client). A wrapper adds -d so nothing attaches.
  cat > "$T/tmux-detached" <<'W'
#!/bin/sh
for a; do shift; if [ "$a" = new-session ]; then set -- "$@" new-session -d; else set -- "$@" "$a"; fi; done
exec tmux "$@"
W
  cat > "$T/agent-env" <<A
#!/bin/sh
printf '%s' "\${CG_WORKSPACE-unset}" > "$T/agent.ws.tmp" && mv "$T/agent.ws.tmp" "$T/agent.ws"
A
  chmod +x "$T/tmux-detached" "$T/agent-env"
  for ws in "$T/ws one" ""; do
    rm -f "$T/agent.ws"
    if [ -n "$ws" ]; then
      env -u TMUX CG_WORKSPACE="$ws" CG_TMUX_SOCKET="$sock" CG_TMUX_ASSUME_TTY=1 CG_TMUX_BIN="$T/tmux-detached" "$LAUNCH" launch -- "$T/agent-env" >/dev/null 2>&1
      want=$ws
    else
      env -u TMUX -u CG_WORKSPACE CG_TMUX_SOCKET="$sock" CG_TMUX_ASSUME_TTY=1 CG_TMUX_BIN="$T/tmux-detached" "$LAUNCH" launch -- "$T/agent-env" >/dev/null 2>&1
      want=unset
    fi
    i=0; while [ ! -e "$T/agent.ws" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
    got=$(cat "$T/agent.ws" 2>/dev/null)
    [ "$got" = "$want" ] && ok || bad "real tmux: the agent's CG_WORKSPACE is '$got', want '$want'"
  done
  tmux -L "$sock" kill-server 2>/dev/null

  # A server started by a launch with CG_WORKSPACE keeps no copy of it: a later
  # session without one gets none, not the first session's workspace.
  sock2="cg-tmux-test2-$$"
  rm -f "$T/agent.ws"
  env -u TMUX CG_WORKSPACE="$T/first" CG_TMUX_SOCKET="$sock2" CG_TMUX_ASSUME_TTY=1 CG_TMUX_BIN="$T/tmux-detached" "$LAUNCH" launch -- sh -c "sleep 30" >/dev/null 2>&1
  env -u TMUX -u CG_WORKSPACE CG_TMUX_SOCKET="$sock2" CG_TMUX_ASSUME_TTY=1 CG_TMUX_BIN="$T/tmux-detached" "$LAUNCH" launch -- "$T/agent-env" >/dev/null 2>&1
  i=0; while [ ! -e "$T/agent.ws" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
  got=$(cat "$T/agent.ws" 2>/dev/null)
  [ "$got" = unset ] && ok || bad "real tmux: a session on a server started with CG_WORKSPACE gets '$got', want 'unset'"
  tmux -L "$sock2" kill-server 2>/dev/null

  # CLAUDE_CONFIG_DIR and Warp's tab variables on a server that is already
  # running, started from a terminal with another config folder in its
  # environment (as `setenv -g` or an older cg-tmux would leave it). The agent
  # writes "<CLAUDE_CONFIG_DIR>|<WARP_FOCUS_URL>" to $T/seat.<its argument>.
  cat > "$T/agent-seat" <<A
#!/bin/sh
printf '%s|%s' "\${CLAUDE_CONFIG_DIR-unset}" "\${WARP_FOCUS_URL-unset}" > "$T/seat.\$1.tmp" && mv "$T/seat.\$1.tmp" "$T/seat.\$1"
sleep 30
A
  chmod +x "$T/agent-seat"
  seat_of() { # seat_of <tag> <want>: wait for $T/seat.<tag>, compare
    local i=0 got
    while [ ! -e "$T/seat.$1" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
    got=$(cat "$T/seat.$1" 2>/dev/null)
    [ "$got" = "$2" ] && ok || bad "real tmux, $1: the agent sees '$got', want '$2'"
  }
  sock3="cg-tmux-test3-$$"
  env -u TMUX CLAUDE_CONFIG_DIR="$T/stray" WARP_FOCUS_URL=tab0 tmux -L "$sock3" -f "$CONF" new-session -d -s base 'sleep 60'
  env -u TMUX CLAUDE_CONFIG_DIR="$T/seat a" WARP_FOCUS_URL=tab1 CG_TMUX_SOCKET="$sock3" CG_TMUX_ASSUME_TTY=1 CG_TMUX_BIN="$T/tmux-detached" "$LAUNCH" launch -- "$T/agent-seat" a >/dev/null 2>&1
  seat_of a "$T/seat a|tab1"
  env -u TMUX WARP_FOCUS_URL=tab2 CG_TMUX_SOCKET="$sock3" CG_TMUX_ASSUME_TTY=1 CG_TMUX_BIN="$T/tmux-detached" "$LAUNCH" launch -- "$T/agent-seat" b >/dev/null 2>&1
  seat_of b "unset|tab2"
  # each session by the agent it started, not by name order (names hold the time of day)
  # (tmux quotes an argument with ' or ", depending on what it contains)
  sess_of() { tmux -L "$1" list-panes -a -F '#{session_name}|#{pane_start_command}' | sed -n "s/^\([^|]*\)|.*agent-seat[\"']* $2[\"']*\$/\1/p" | head -1; }
  sa=$(sess_of "$sock3" a) sb=$(sess_of "$sock3" b)
  [ -n "$sa" ] && [ -n "$sb" ] && [ "$sa" != "$sb" ] && ok || bad "real tmux: sessions of agents a and b not found ('$sa', '$sb')"
  # windows the sessions open later (as a `tmux new-window` from inside would) keep each session's value
  tmux -L "$sock3" new-window -t "=$sa:" "$T/agent-seat a2"
  seat_of a2 "$T/seat a|tab1"
  tmux -L "$sock3" new-window -t "=$sb:" "$T/agent-seat b2"
  seat_of b2 "unset|tab2"
  # reattaching from a terminal (a pty from script(1)) without CLAUDE_CONFIG_DIR and
  # with another Warp tab: later windows keep the config folder and get the new tab
  printf '#!/bin/sh\nexec env -u CLAUDE_CONFIG_DIR WARP_FOCUS_URL=tab3 TERM=xterm tmux -L "%s" attach -t "=%s" \\; new-window "%s a3" \\; detach-client\n' "$sock3" "$sa" "$T/agent-seat" > "$T/reattach"
  chmod +x "$T/reattach"
  if script --version 2>/dev/null | grep -q util-linux; then
    script -qec "$T/reattach" /dev/null </dev/null >/dev/null 2>&1
  else # BSD / macOS
    script -q /dev/null "$T/reattach" </dev/null >/dev/null 2>&1
  fi
  seat_of a3 "$T/seat a|tab3"
  tmux -L "$sock3" kill-server 2>/dev/null

  # A server that is already running picks up the bundled tmux.conf with
  # source-file, without a restart, and sourcing it again adds nothing twice.
  sock4="cg-tmux-test4-$$"
  tmux -L "$sock4" -f /dev/null new-session -d -s t 'sleep 60'
  ue0=$(tmux -L "$sock4" show -gv update-environment 2>/dev/null)
  tf0=$(tmux -L "$sock4" show -gv terminal-features 2>/dev/null)
  tmux -L "$sock4" source-file "$CONF" && tmux -L "$sock4" source-file "$CONF"
  ue=$(tmux -L "$sock4" show -gv update-environment 2>/dev/null)
  tf=$(tmux -L "$sock4" show -gv terminal-features 2>/dev/null)
  for v in WARP_FOCUS_URL WARP_TERMINAL_SESSION_UUID WARP_CLIENT_VERSION WARP_CLI_AGENT_PROTOCOL_VERSION; do
    n=$(printf '%s\n' "$ue" | grep -cx "$v")
    [ "$n" = 1 ] && ok || bad "source-file twice: update-environment has $v $n times, want 1"
  done
  [ "$(printf '%s\n' "$ue" | grep -vx 'WARP_[A-Z_]*')" = "$ue0" ] && ok || bad "source-file: tmux's own update-environment entries changed: $ue"
  [ "$(printf '%s\n' "$tf" | grep -cx '\*:RGB')" = 1 ] && ok || bad "source-file twice: terminal-features has *:RGB $(printf '%s\n' "$tf" | grep -cx '\*:RGB') times, want 1"
  [ "$(printf '%s\n' "$tf" | grep -cx '\*:hyperlinks')" = 1 ] && ok || bad "source-file twice: terminal-features has *:hyperlinks $(printf '%s\n' "$tf" | grep -cx '\*:hyperlinks') times, want 1"
  [ "$(printf '%s\n' "$tf" | grep -vx -e '\*:RGB' -e '\*:hyperlinks')" = "$tf0" ] && ok || bad "source-file: tmux's own terminal-features entries changed: $tf"
  # a session created after that takes the Warp variables from its client
  rm -f "$T/seat.c"
  env -u TMUX WARP_FOCUS_URL=tab4 CG_TMUX_SOCKET="$sock4" CG_TMUX_ASSUME_TTY=1 CG_TMUX_BIN="$T/tmux-detached" "$LAUNCH" launch -- "$T/agent-seat" c >/dev/null 2>&1
  sc=$(sess_of "$sock4" c)
  if [ -n "$sc" ]; then
    tmux -L "$sock4" new-window -t "=$sc:" "$T/agent-seat c2"
    seat_of c2 "unset|tab4"
  else
    bad "real tmux, after source-file: session of agent c not found"
  fi
  tmux -L "$sock4" kill-server 2>/dev/null

  # A link (OSC 8) printed in a pane reaches an attached terminal that tmux doesn't
  # recognise (a pty from script(1), which answers no query): what tmux sends there
  # is recorded. tmux before 3.4 can't pass links on, and must still show the text.
  # tmux may send the text in pieces, down to single characters, each with its own
  # link, cursor and colour sequences. So the record is read as a terminal reads it.
  sock5="cg-tmux-test5-$$"
  cat > "$T/print-link" <<'A'
#!/bin/sh
printf '\033]8;;https://example.com/cg-link\033\\linktext\033]8;;\033\\\n'
sleep 1
tmux detach-client
A
  tmux -L "$sock5" -f "$CONF" new-session -d -s t 'sleep 60'
  tmux -L "$sock5" set -g status off # tmux can draw it between two pieces of the text
  printf '#!/bin/sh\nexec env -u TMUX TERM=xterm-256color tmux -L "%s" attach -t "=t" \\; new-window "%s"\n' "$sock5" "$T/print-link" > "$T/attach-link"
  chmod +x "$T/print-link" "$T/attach-link"
  if script --version 2>/dev/null | grep -q util-linux; then
    script -qec "$T/attach-link" "$T/link.out" </dev/null >/dev/null 2>&1
  else # BSD / macOS
    script -q "$T/link.out" "$T/attach-link" </dev/null >/dev/null 2>&1
  fi
  # shown <record> [url]: the text without its escape sequences; with a url, only
  # what is shown while a link to it is open
  shown() {
    LC_ALL=C awk -v url="${2-}" '
      BEGIN { RS = "\033" } # so a record is what follows an ESC, up to the next one
      {
        kind = NR == 1 ? "" : substr($0, 1, 1); text = $0
        if (kind == "]" && substr($0, 2, 2) == "8;") { # a link starts, or ends (no url)
          link = substr($0, 4); link = substr(link, index(link, ";") + 1); next
        } else if (kind == "]") { # a title or a query, ended by BEL or by ESC and a backslash
          i = index($0, "\007"); text = i ? substr($0, i + 1) : ""
        } else if (kind == "[") sub(/^.[^A-Za-z@~]*./, "", text) # cursor, colour, clearing
        else if (kind == "(" || kind == ")") text = substr($0, 3) # character set
        else if (NR > 1) text = substr($0, 2)
        if (url == "" || link == url) { gsub(/[[:cntrl:]]/, "", text); out = out text }
      }
      END { print out }' "$1"
  }
  case "$(shown "$T/link.out")" in
    *linktext*) ok ;; *) bad "real tmux: the link's text doesn't reach the attached terminal" ;;
  esac
  # "<version's digits>|<1 from 3.4 on>"; a version without digits (master) counts as new
  case "$(tmux -L "$sock5" display -p -t t '#{s/[^0-9.]//:version}|#{e|>=|f|0:#{s/[^0-9.]//:version},3.4}' 2>/dev/null)" in
    [0-9]*'|0') links= ;; *) links=1 ;;
  esac
  if [ -n "$links" ]; then
    case "$(shown "$T/link.out" https://example.com/cg-link)" in
      *linktext*) ok ;; *) bad "real tmux: the text reaches the attached terminal without its link" ;;
    esac
  fi
  tmux -L "$sock5" kill-server 2>/dev/null
fi

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
