#!/usr/bin/env bash
# reminders SessionStart hook (matcher "startup", a new session): shows the
# reminders due today and overdue, through cg remind session-start. It never
# fails or blocks a session: it exits 0 whatever happens, does nothing when cg
# is missing or CG_REMIND_SESSION=off, and passes on cg's output only when it
# is the agenda's JSON object (one line).
command -v cg >/dev/null 2>&1 || exit 0
[ "${CG_REMIND_SESSION:-}" = off ] && exit 0
out=$(cg --no-auto-update remind session-start </dev/null 2>/dev/null)
case "$out" in
  *$'\n'*) ;;
  '{"systemMessage":'*) printf '%s\n' "$out" ;;
esac
exit 0
