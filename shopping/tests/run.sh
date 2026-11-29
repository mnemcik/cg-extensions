#!/usr/bin/env bash
# Test suite for bin/cg-shop. Runs in throwaway git repos; never touches the
# caller's workspace.
#
#   tests/run.sh

set -u
here=$(cd "$(dirname "$0")" && pwd)
SHOP="$here/../bin/cg-shop"

T=$(mktemp -d "${TMPDIR:-/tmp}/cg-shop-test.XXXXXX")
trap 'rm -rf "$T"' EXIT

pass=0 fail=0
ok()   { pass=$((pass + 1)); }
bad()  { fail=$((fail + 1)); printf 'FAIL: %s\n' "$*" >&2; }

# expect NAME WANT_EXIT CMD... — run CMD, capture stdout+stderr in $out.
# path_of PREFIX — the one item file whose id starts with PREFIX.
path_of() { ls shopping/"$1"*.md 2>/dev/null | head -1; }

expect() {
  local name=$1 want=$2; shift 2
  out=$("$@" 2>&1); local got=$?
  if [ "$got" -eq "$want" ]; then ok; else bad "$name: exit $got, want $want; output: $out"; fi
}
contains() { case "$out" in *"$2"*) ok ;; *) bad "$1: output lacks '$2'; output: $out" ;; esac; }
lacks()    { case "$out" in *"$2"*) bad "$1: output has '$2'; output: $out" ;; *) ok ;; esac; }
file_has() { if grep -qxF -- "$3" "$2"; then ok; else bad "$1: $2 lacks line '$3'"; fi; }

newrepo() {
  rm -rf "$T/ws"; mkdir -p "$T/ws"; cd "$T/ws" || exit 1
  git init -q -b main; git commit -q --allow-empty -m init
}

export CG_SHOP_TODAY=2026-11-13
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset CG_SHOP_DIR CG_SESSION_WORKTREE CG_EXTENSION_WORKSPACE

# ---------------------------------------------------------------- add
newrepo
expect "add basic" 0 "$SHOP" add "ESP32-C6 module" --supplier LCSC --qty 10 --project "Weather Station" --part C5366877
contains "add prints id" "added 2026-11-13-esp32-c6-module-"
f=$(path_of 2026-11-13-esp32-c6-module-)
case "$f" in shopping/2026-11-13-esp32-c6-module-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f].md) ok ;; *) bad "id should be date-slug-6hex: $f" ;; esac
[ -f "$f" ] && ok || bad "add: $f not created"
file_has "add title" "$f" 'title: "ESP32-C6 module"'
file_has "add status" "$f" 'status: needed'
file_has "add supplier slug" "$f" 'supplier: "lcsc"'
file_has "add qty" "$f" 'qty: 10'
file_has "add project slug" "$f" 'project: "weather-station"'
file_has "add part" "$f" 'part: "C5366877"'
file_has "add added" "$f" 'added: 2026-11-13'

expect "add quotes and note" 0 "$SHOP" add 'Resistor 10k "0603" \ pack' -s lcsc -q 100 -p weather-station --note "any brand"
g=$(path_of 2026-11-13-resistor-10k-0603-pack-)
file_has "add escapes" "$g" 'title: "Resistor 10k \"0603\" \\ pack"'
file_has "add note body" "$g" 'any brand'

expect "add same title twice" 0 "$SHOP" add "ESP32-C6 module" --supplier lcsc
contains "duplicate gets its own id" "added 2026-11-13-esp32-c6-module-"
[ "$(ls shopping | grep -c '^2026-11-13-esp32-c6-module')" -eq 2 ] && ok || bad "duplicate title should make a second file"

expect "add needs supplier" 2 "$SHOP" add "thing"
expect "add needs title" 2 "$SHOP" add --supplier lcsc
expect "add rejects qty 0" 2 "$SHOP" add thing -s lcsc -q 0
expect "add rejects qty text" 2 "$SHOP" add thing -s lcsc -q ten
expect "add rejects bad date" 2 "$SHOP" add thing -s lcsc --needed-by 13.11.2026
expect "add unknown option" 2 "$SHOP" add thing -s lcsc --colour red
expect "add strips newlines and tabs" 0 "$SHOP" add "two
lines	here" -s lcsc --part "C1
C2"
contains "newline-free id" "added 2026-11-13-two-lines-here-"
nl=$(path_of 2026-11-13-two-lines-here-)
file_has "newline-free title" "$nl" 'title: "two lines here"'
file_has "newline-free part" "$nl" 'part: "C1 C2"'
rm -f "$nl"
expect "add rejects blank title" 2 "$SHOP" add "   " -s lcsc
expect "add rejects a date with a newline" 2 "$SHOP" add thing -s lcsc --needed-by "2026-01-01
evil: 1"
expect "add trims title" 0 "$SHOP" add "  Spaced  " -s trimshop
file_has "title trimmed" "$(path_of 2026-11-13-spaced-)" 'title: "Spaced"'
rm -f "$(path_of 2026-11-13-spaced-)"
expect "add dev kit" 0 "$SHOP" add "Dev kit" -s DigiKey -p lamp --needed-by 2026-12-01

# ---------------------------------------------------------------- list
expect "list default" 0 "$SHOP" list
contains "list groups digikey" "digikey (1 needed)"
contains "list groups lcsc" "lcsc (3 needed)"
contains "list shows part" "[C5366877]"
contains "list shows needed-by" "by 2026-12-01"
contains "list unescapes title" 'Resistor 10k "0603" \ pack'
expect "list by project" 0 "$SHOP" list --by project
contains "list by project, no project group" "(no project) (1 needed)"
contains "list by project, lamp" "lamp (1 needed)"
expect "list filter supplier" 0 "$SHOP" list --supplier LCSC
lacks "list filter excludes digikey" "Dev kit"
expect "list filter project" 0 "$SHOP" list --project lamp
lacks "list project filter excludes lcsc" "ESP32"
expect "list tsv" 0 "$SHOP" list --tsv
[ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" -eq 5 ] && ok || bad "list --tsv: want header + 4 rows; got: $out"
expect "list supplier with no letters" 2 "$SHOP" list --supplier '!!!'
expect "order supplier with no letters" 2 "$SHOP" order '!!!'
expect "list bad --by" 2 "$SHOP" list --by colour
expect "list bad --status" 2 "$SHOP" list --status lost

# ---------------------------------------------------------------- order
expect "order nothing from unknown supplier" 1 "$SHOP" order mouser
expect "order needs supplier" 2 "$SHOP" order
expect "order lcsc" 0 "$SHOP" order LCSC --ref LC123
contains "order count" "3 item(s) from lcsc marked ordered (order LC123)"
file_has "order status" "$f" 'status: ordered'
file_has "order date" "$f" 'ordered: 2026-11-13'
file_has "order ref" "$f" 'order_ref: "LC123"'
file_has "order keeps fields" "$f" 'part: "C5366877"'
[ "$(grep -c '^status:' "$f")" -eq 1 ] && ok || bad "order: status line duplicated in $f"
expect "order again: nothing left" 1 "$SHOP" order lcsc
expect "list after order" 0 "$SHOP" list
contains "list shows ordered group" "lcsc (3 ordered)"
contains "list shows order ref" "order LC123"

# order restricted to ids
expect "add two more" 0 "$SHOP" add "Header pins" -s lcsc
expect "add two more" 0 "$SHOP" add "Jumper wires" -s lcsc
expect "order one id" 0 "$SHOP" order lcsc 2026-11-13-header
contains "order one id count" "1 item(s) from lcsc marked ordered"
file_has "the other stays needed" "$(path_of 2026-11-13-jumper-wires)" 'status: needed'
expect "order id of another supplier" 1 "$SHOP" order lcsc 2026-11-13-dev-kit

# ---------------------------------------------------------------- receive / cancel
expect "ambiguous prefix" 1 "$SHOP" receive 2026-11-13-esp
contains "ambiguous names matches" "matches 2 items"
expect "unknown id" 1 "$SHOP" receive nope
expect "receive by ref" 0 "$SHOP" receive --ref LC123
file_has "receive status" "$f" 'status: received'
file_has "receive date" "$f" 'received: 2026-11-13'
file_has "receive keeps project" "$f" 'project: "weather-station"'
expect "receive unknown ref" 1 "$SHOP" receive --ref NOPE
expect "receive by id" 0 "$SHOP" receive 2026-11-13-header
expect "receive twice is a no-op" 0 "$SHOP" receive 2026-11-13-header
contains "receive twice says so" "already received"
expect "cancel" 0 "$SHOP" cancel 2026-11-13-dev
file_has "cancel status" "$(path_of 2026-11-13-dev-kit)" 'status: cancelled'
expect "cannot receive cancelled" 1 "$SHOP" receive 2026-11-13-dev
expect "cannot cancel received" 1 "$SHOP" cancel 2026-11-13-header
expect "cancel takes no ref" 2 "$SHOP" cancel --ref LC123
expect "receive needs ids" 2 "$SHOP" receive

expect "list open hides closed" 0 "$SHOP" list
lacks "open hides received" "received"
lacks "open hides cancelled" "Dev kit"
contains "open keeps needed" "Jumper wires"
expect "list all" 0 "$SHOP" list --all --by none
contains "all shows cancelled" "cancelled    1 x Dev kit"
contains "all shows received" "received    10 x ESP32-C6 module"
expect "list status filter" 0 "$SHOP" list --status received --tsv
[ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" -eq 5 ] && ok || bad "list --status received: want header + 4 rows; got: $out"

expect "id with a slash is refused" 1 "$SHOP" cancel ../notes/x
expect "id with a dot start is refused" 1 "$SHOP" show ..
mkdir -p notes && printf 'plain\n' >notes/x.md
expect "traversal via show is refused" 1 "$SHOP" show ../notes/x
[ "$(cat notes/x.md)" = plain ] && ok || bad "traversal changed notes/x.md"
expect "show" 0 "$SHOP" show 2026-11-13-jumper
contains "show prints file" 'title: "Jumper wires"'

# ---------------------------------------------------------------- misc
expect "help" 0 "$SHOP" help
expect "no args is help" 0 "$SHOP"
expect "unknown command" 2 "$SHOP" frobnicate
expect "version" 0 "$SHOP" version
expect "empty list" 0 env CG_SHOP_DIR="$T/empty" "$SHOP" list
contains "empty list says so" "No items."
mkdir -p "$T/nogit"
out=$(cd "$T/nogit" && GIT_CEILING_DIRECTORIES="$T" "$SHOP" list 2>&1)
[ $? -eq 1 ] && ok || bad "outside git should exit 1: $out"

# A file someone edited by hand (single quotes, no quotes, extra keys) still reads.
cat >shopping/2026-11-12-hand-written.md <<'EOF'
---
title: Soldering tips
status: needed
supplier: 'local-shop'
qty: 3
colour: red
---
EOF
expect "hand-written file" 0 "$SHOP" list --supplier local-shop
contains "hand-written file reads" "3 x Soldering tips"

# A file with no frontmatter cannot be changed, and says so.
printf 'just text\n' >shopping/2026-11-12-plain.md
expect "status change on plain file fails" 1 "$SHOP" cancel 2026-11-12-plain
contains "plain file message" "no frontmatter"
[ "$(cat shopping/2026-11-12-plain.md)" = "just text" ] && ok || bad "plain file was changed"
rm -f shopping/2026-11-12-plain.md

# CRLF (a Windows checkout with core.autocrlf=true) reads and updates.
printf -- '---\r\ntitle: "Flux pen"\r\nstatus: needed\r\nsupplier: "crlf-shop"\r\nqty: 2\r\n---\r\n' >shopping/2026-11-12-flux-pen-crlf.md
expect "crlf list" 0 "$SHOP" list --supplier crlf-shop
contains "crlf item listed" "2 x Flux pen"
expect "crlf order" 0 "$SHOP" order crlf-shop
file_has "crlf order applied" shopping/2026-11-12-flux-pen-crlf.md 'status: ordered'

# An item without a supplier gets its own group instead of vanishing.
printf -- '---\ntitle: "Mystery part"\nstatus: needed\nqty: 1\n---\n' >shopping/2026-11-12-mystery.md
expect "no supplier list" 0 "$SHOP" list
contains "no supplier group" "(no supplier) (1 needed)"
contains "no supplier item shown" "Mystery part"
rm -f shopping/2026-11-12-mystery.md

# An unknown hand-typed status is counted under its own name.
printf -- '---\ntitle: "Odd"\nstatus: Needed\nsupplier: "odd"\nqty: 1\n---\n' >shopping/2026-11-12-odd.md
expect "odd status" 0 "$SHOP" list --all --supplier odd
contains "odd status header" "odd (1 Needed)"
rm -f shopping/2026-11-12-odd.md

# A group mixing known and unknown statuses lists the known ones first, in order.
printf -- '---\ntitle: "A"\nstatus: ordered\nsupplier: "mix"\nqty: 1\n---\n' >shopping/2026-11-12-mix-a.md
printf -- '---\ntitle: "B"\nstatus: needed\nsupplier: "mix"\nqty: 1\n---\n' >shopping/2026-11-12-mix-b.md
printf -- '---\ntitle: "C"\nstatus: weird\nsupplier: "mix"\nqty: 1\n---\n' >shopping/2026-11-12-mix-c.md
expect "mixed statuses" 0 "$SHOP" list --all --supplier mix
contains "mixed header" "mix (1 needed, 1 ordered, 1 weird)"
rm -f shopping/2026-11-12-mix-*.md

# A newline in an order ref can't break the frontmatter.
expect "add for newline ref" 0 "$SHOP" add "Tape" -s tapeshop
expect "order newline ref" 0 "$SHOP" order tapeshop --ref "L1
L2"
file_has "newline ref flattened" "$(path_of 2026-11-13-tape-)" 'order_ref: "L1 L2"'
expect "receive newline ref" 0 "$SHOP" receive --ref "L1
L2"

# A ref with a backslash matches literally.
expect "add for backslash ref" 0 "$SHOP" add "Wick" -s wickshop
expect "order backslash ref" 0 "$SHOP" order wickshop --ref 'A\B'
expect "receive backslash ref" 0 "$SHOP" receive --ref 'A\B'
contains "backslash ref received" "received 2026-11-13-wick-"

# ---------------------------------------------------------------- parallel worktrees land cleanly
# The design claim: two sessions adding items in separate worktrees never conflict.
newrepo
git worktree add -q -b s1 "$T/w1" && git worktree add -q -b s2 "$T/w2"
(cd "$T/w1" && "$SHOP" add "Item one" -s lcsc >/dev/null && "$SHOP" add "Same part" -s lcsc -p a >/dev/null && git add shopping && git commit -q -m one)
(cd "$T/w2" && "$SHOP" add "Item two" -s lcsc >/dev/null && "$SHOP" add "Same part" -s lcsc -p b >/dev/null && git add shopping && git commit -q -m two)
git merge -q --ff-only s1
if (cd "$T/w2" && git rebase -q main >/dev/null 2>&1); then ok; else bad "parallel adds conflicted on rebase"; fi
git merge -q --ff-only s2
expect "both items after landing" 0 "$SHOP" list
contains "item one landed" "Item one"
contains "item two landed" "Item two"
contains "same title from both landed" "lcsc (4 needed)"

# ---------------------------------------------------------------- where cg shop reads and writes (cg 2.0+)
# The root, first match wins: CG_SHOP_DIR; CG_SESSION_WORKTREE; CG_EXTENSION_WORKSPACE
# when the current directory is inside it; CG_EXTENSION_WORKSPACE set and the directory
# outside it: reads use it, writes are refused; neither set: the current work tree.
newrepo
ws=$T/ws
"$SHOP" add "Main item" -s lcsc >/dev/null
git add shopping && git commit -q -m main-item
git worktree add -q -b session "$T/wt"
mkdir -p "$T/ext" "$T/ws2" "$T/shopdir"
(cd "$T/ext" && git init -q -b main)
count() { ls "$1"/shopping/*.md 2>/dev/null | wc -l | tr -d ' '; }

# The session's worktree wins over the current directory and the serving workspace.
out=$(cd "$T/ext" && CG_SESSION_WORKTREE="$T/wt" CG_EXTENSION_WORKSPACE="$ws" "$SHOP" add "To worktree" -s lcsc 2>&1)
[ $? -eq 0 ] && ok || bad "session worktree: add failed: $out"
ls "$T/wt"/shopping/*-to-worktree-*.md >/dev/null 2>&1 && ok || bad "session worktree: item not in the worktree"
[ "$(count "$T/ext")" -eq 0 ] && ok || bad "session worktree: item written to the current directory"
[ "$(count "$ws")" -eq 1 ] && ok || bad "session worktree: item written to the main checkout"
out=$(cd "$ws" && CG_SESSION_WORKTREE="$T/wt" "$SHOP" list 2>&1)
case "$out" in *"To worktree"*) ok ;; *) bad "session worktree: list reads the worktree: $out" ;; esac
out=$(cd "$T/ext" && CG_SESSION_WORKTREE="$T/gone" CG_EXTENSION_WORKSPACE="$ws" "$SHOP" add "Lost" -s lcsc 2>&1)
[ $? -eq 1 ] && ok || bad "missing session worktree: want exit 1: $out"
case "$out" in *"CG_SESSION_WORKTREE"*) ok ;; *) bad "missing session worktree: message lacks the variable: $out" ;; esac
[ ! -e "$T/gone" ] && ok || bad "missing session worktree: it was created"

# Inside the serving workspace (a subdirectory, reached through a symlink): its root.
mkdir -p "$ws/projects/lamp" && ln -s "$ws" "$T/ws-link"
out=$(cd "$T/ws-link/projects/lamp" && CG_EXTENSION_WORKSPACE="$ws" "$SHOP" add "Inside" -s lcsc 2>&1)
[ $? -eq 0 ] && ok || bad "inside workspace: add failed: $out"
ls "$ws"/shopping/*-inside-*.md >/dev/null 2>&1 && ok || bad "inside workspace: item not at the workspace root"
out=$(cd "$ws/projects/lamp" && CG_EXTENSION_WORKSPACE="$T/ws-link" "$SHOP" add "Inside link" -s lcsc 2>&1)
[ $? -eq 0 ] && ok || bad "inside workspace given as a symlink: add failed: $out"
ls "$ws"/shopping/*-inside-link-*.md >/dev/null 2>&1 && ok || bad "inside workspace given as a symlink: item not at the workspace root"
# a git repo nested in the workspace still writes to the workspace, not the nested repo
mkdir -p "$ws/projects/nested" && (cd "$ws/projects/nested" && git init -q -b main)
out=$(cd "$ws/projects/nested" && CG_EXTENSION_WORKSPACE="$ws" "$SHOP" add "Nested" -s lcsc 2>&1)
ls "$ws"/shopping/*-nested-*.md >/dev/null 2>&1 && ok || bad "nested repo: item not at the workspace root: $out"
[ "$(count "$ws/projects/nested")" -eq 0 ] && ok || bad "nested repo: item written to the nested repo"

# Outside the serving workspace, no session worktree: writes are refused, reads work.
before=$(count "$ws")
for cmd in "add Refused -s lcsc" "order lcsc" "receive x" "cancel x"; do
  # shellcheck disable=SC2086
  out=$(cd "$T/ext" && CG_EXTENSION_WORKSPACE="$ws" "$SHOP" $cmd 2>&1)
  [ $? -eq 1 ] && ok || bad "outside, $cmd: want exit 1: $out"
  case "$out" in *"cg worktree create"*"cg session set-context --worktree"*) ok ;; *) bad "outside, $cmd: message lacks the fixes: $out" ;; esac
done
[ "$(count "$T/ext")" -eq 0 ] && ok || bad "outside: an item was written to the current directory"
[ "$(count "$ws")" -eq "$before" ] && ok || bad "outside: an item was written to the workspace"
out=$(cd "$T/ext" && CG_EXTENSION_WORKSPACE="$ws" "$SHOP" list 2>&1)
[ $? -eq 0 ] && ok || bad "outside: list failed: $out"
case "$out" in *"Main item"*) ok ;; *) bad "outside: list does not read the workspace: $out" ;; esac
id=$(cd "$ws" && ls shopping | grep -- '-main-item-' | sed 's/\.md$//')
out=$(cd "$T/ext" && CG_EXTENSION_WORKSPACE="$ws" "$SHOP" show "$id" 2>&1)
case "$out" in *'title: "Main item"'*) ok ;; *) bad "outside: show does not read the workspace: $out" ;; esac
# a sibling whose name starts with the workspace's is outside it
out=$(cd "$T/ws2" && CG_EXTENSION_WORKSPACE="$ws" "$SHOP" add "Sibling" -s lcsc 2>&1)
[ $? -eq 1 ] && ok || bad "sibling directory ws2 counts as inside ws: $out"
# outside, not even in a git repo: still the refusal, not the "not inside a git work tree" error
mkdir -p "$T/plain"
out=$(cd "$T/plain" && GIT_CEILING_DIRECTORIES="$T" CG_EXTENSION_WORKSPACE="$ws" "$SHOP" add "Plain" -s lcsc 2>&1)
case "$out" in *"cg worktree create"*) ok ;; *) bad "outside, no git: want the refusal: $out" ;; esac
out=$(cd "$T/ext" && CG_EXTENSION_WORKSPACE="$T/no-such-ws" "$SHOP" list 2>&1)
[ $? -eq 1 ] && ok || bad "missing workspace: want exit 1: $out"

# A workspace in a subfolder of its repo keeps the repo's one list (as 0.1.0 did).
mkdir -p "$T/repo" && (cd "$T/repo" && git init -q -b main && mkdir -p sub/ws/proj)
out=$(cd "$T/repo/sub/ws/proj" && CG_EXTENSION_WORKSPACE="$T/repo/sub/ws" "$SHOP" add "Sub item" -s lcsc 2>&1)
ls "$T/repo"/shopping/*-sub-item-*.md >/dev/null 2>&1 && ok || bad "workspace in a subfolder: item not at the repo root: $out"
[ ! -e "$T/repo/sub/ws/shopping" ] && ok || bad "workspace in a subfolder: a second list was started"
out=$(cd "$T/ext" && CG_EXTENSION_WORKSPACE="$T/repo/sub/ws" "$SHOP" list 2>&1)
case "$out" in *"Sub item"*) ok ;; *) bad "workspace in a subfolder: outside read misses the repo's list: $out" ;; esac

# GIT_DIR / GIT_WORK_TREE (a git hook's environment) don't move the workspace's list.
out=$(cd "$T/repo/sub/ws/proj" && GIT_DIR="$T/ext/.git" GIT_WORK_TREE="$T/ext" CG_EXTENSION_WORKSPACE="$T/repo/sub/ws" "$SHOP" add "Hook item" -s lcsc 2>&1)
ls "$T/repo"/shopping/*-hook-item-*.md >/dev/null 2>&1 && ok || bad "GIT_DIR set: item not at the workspace's repo root: $out"

# Letter case: on a case-insensitive disk (macOS default) a workspace path in other
# case is still the same directory.
mkdir -p "$T/CaseWs/proj"
if [ "$T/CaseWs" -ef "$T/casews" ]; then
  out=$(cd "$T/CaseWs/proj" && CG_EXTENSION_WORKSPACE="$T/casews" "$SHOP" add "Case item" -s lcsc 2>&1)
  [ $? -eq 0 ] && ok || bad "workspace in other letter case counts as outside: $out"
fi

# A file given as the workspace is refused with a message naming the variable.
out=$(cd "$T/ext" && CG_EXTENSION_WORKSPACE="$T/ext/.git/HEAD" "$SHOP" list 2>&1)
[ $? -eq 1 ] && ok || bad "workspace that is a file: want exit 1: $out"
case "$out" in *"CG_EXTENSION_WORKSPACE"*"not a directory"*) ok ;; *) bad "workspace that is a file: message: $out" ;; esac

# CG_SHOP_DIR (the explicit override) wins over all of them.
out=$(cd "$T/ext" && CG_SHOP_DIR="$T/shopdir" CG_SESSION_WORKTREE="$T/wt" CG_EXTENSION_WORKSPACE="$ws" "$SHOP" add "Override" -s lcsc 2>&1)
[ $? -eq 0 ] && ok || bad "CG_SHOP_DIR: add failed: $out"
ls "$T/shopdir"/*-override-*.md >/dev/null 2>&1 && ok || bad "CG_SHOP_DIR: item not in CG_SHOP_DIR"
out=$(cd "$T/ext" && CG_SHOP_DIR="$T/shopdir" CG_EXTENSION_WORKSPACE="$ws" "$SHOP" add "Override two" -s lcsc 2>&1)
[ $? -eq 0 ] && ok || bad "CG_SHOP_DIR outside the workspace: add refused: $out"

# Neither set (cg-shop run directly, or through cg's $PATH fallback): the current work tree, as before.
out=$(cd "$T/ext" && "$SHOP" add "Here" -s lcsc 2>&1)
[ $? -eq 0 ] && ok || bad "no cg variables: add failed: $out"
[ "$(count "$T/ext")" -eq 1 ] && ok || bad "no cg variables: item not in the current work tree"
# empty values count as unset
out=$(cd "$T/ext" && CG_SESSION_WORKTREE= CG_EXTENSION_WORKSPACE= "$SHOP" add "Here too" -s lcsc 2>&1)
ls "$T/ext"/shopping/*-here-too-*.md >/dev/null 2>&1 && ok || bad "empty cg variables: item not in the current work tree: $out"
cd "$ws" || exit 1

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
