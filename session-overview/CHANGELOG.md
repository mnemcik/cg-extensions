# Changelog

## 0.1.0

- **Added:** `cg overview [--everywhere] [--stale] [--watch [SECONDS]]`: the workspace's sessions grouped by who acts next (Waiting on you, Turn ended, Working, Ended, Claim only, Paused), from cg's session badges (`cg active --all --json`) joined with Claude Code's own session status (`claude agents --json --all`). Read-only; requires cg 2.2.0; macOS and Linux.
