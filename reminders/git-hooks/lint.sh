#!/usr/bin/env bash
# reminders pre-commit hook: refuse a commit that stages an invalid
# reminders/*.md file (cg remind lint --staged reads the index being
# committed). It blocks only on lint's own finding; when cg is missing, or
# cg remind can't run (an extension or dispatch problem), the commit goes
# ahead with a warning, so a tooling problem never blocks every commit.
command -v cg >/dev/null 2>&1 || { printf 'reminders: cg not found, so staged reminders were not checked\n' >&2; exit 0; }
out=$(cg --no-auto-update remind lint --staged 2>&1)
rc=$?
[ "$rc" -eq 0 ] && exit 0
case "$out" in
  *"invalid reminder file(s) staged"*)
    printf '%s\n' "$out" >&2
    printf 'reminders: commit refused. Fix the file (cg remind edit, or by hand and check with cg remind lint), stage it, and commit again.\n' >&2
    exit 1 ;;
esac
printf 'reminders: cg remind lint --staged could not run (exit %s), so staged reminders were not checked:\n%s\n' "$rc" "$out" >&2
exit 0
