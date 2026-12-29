#!/usr/bin/env bash
# cg-usage SessionStart hook (matcher "startup", a new session): starts
# `cg usage collect --due` in the background, which updates the workspace's usage
# record when the last complete run is more than a day old, and otherwise ends
# at once. It prints nothing, waits for nothing and never fails a session.
command -v cg >/dev/null 2>&1 || exit 0
cg --no-auto-update usage collect --due </dev/null >/dev/null 2>&1 &
exit 0
