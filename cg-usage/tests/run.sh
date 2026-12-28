#!/usr/bin/env bash
# Test suite for bin/cg-usage, on made-up logs in a temporary folder. It never
# reads the real Claude Code logs, and needs only python3.
#
#   tests/run.sh [unittest arguments, such as -v or -k name]
set -eu
cd "$(dirname "$0")"
exec env PYTHONDONTWRITEBYTECODE=1 python3 test_usage.py "$@"
