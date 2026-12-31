# Changelog

## 0.4.1

- **Fixed:** links in the agent's output (OSC 8 hyperlinks, such as a pull request number that links to its page) reach the terminal on tmux 3.4 and later. Before, tmux dropped the link and kept only its text, except in the terminals it recognises by itself (iTerm2, for example). On tmux 3.2 and 3.3, which can't pass links on, nothing changes.
- **Upgrade:** a tmux server that is already running needs two steps, and neither ends its sessions. Run `tmux -L cg source-file <extension dir>/tmux.conf`. Then detach each attached terminal (`Ctrl+B`, then `d`) and attach it again (`tmux -L cg attach -t <name>`): tmux sets what a terminal can do when it attaches.

## 0.4.0

- **Added:** when `CLAUDE_CONFIG_DIR` is set, the new tmux session gets it, like `CG_WORKSPACE` (`new-session -e`; on tmux before 3.2, `env CLAUDE_CONFIG_DIR=… <agent>`), and it stays out of the tmux server's own environment. `CLAUDE_CONFIG_DIR=<dir> cg` now starts the agent with that config folder on a server that is already running too, and, on tmux 3.2+, windows opened later in its session (`tmux new-window`) get it, also after reattaching from a terminal without it (before 3.2 it reaches only the agent: later windows get the server's value). Before, every session on a running server got the value of the terminal that started the server.
- **Changed:** with no `CLAUDE_CONFIG_DIR` in the terminal, the agent has none even when the server's global environment has one (left by `setenv -g`, or by an earlier version that started the server): the agent then starts as `env -u CLAUDE_CONFIG_DIR <agent>` and its session drops the variable for later windows.
- **Added:** Warp's per-tab variables (`WARP_FOCUS_URL`, `WARP_TERMINAL_SESSION_UUID`, `WARP_CLIENT_VERSION`, `WARP_CLI_AGENT_PROTOCOL_VERSION`) are in tmux's `update-environment`, so a session takes them from the terminal that creates or attaches it, and a notification click focuses that tab instead of the one that started the server.
- **Upgrade:** the `update-environment` change is in `tmux.conf`, which a running server reads only when it starts. To apply it without ending its sessions, run `tmux -L cg source-file <extension dir>/tmux.conf` (sourcing it again adds nothing twice: `terminal-features` is now also set by index instead of appended; on a server started by an earlier version, the first `source-file` adds one more `*:RGB` entry, which changes nothing). The `CLAUDE_CONFIG_DIR` change applies to the next `cg` at once.

## 0.3.0

- **Added:** when `CG_WORKSPACE` is set, the new tmux session gets it (`new-session -e`; on tmux before 3.2, which lacks `-e`, the agent is started as `env CG_WORKSPACE=… <agent>`). cg 2.0+ sets it to the session's workspace, so `cg <command>` typed in the agent's session is served by that workspace even from a directory outside it. A new tmux session takes only `PATH` (and tmux's `update-environment` list) from the `cg` that starts it; every other variable comes from the server, which keeps the environment of the `cg` that started it. So without `-e`, every later session would get the first session's workspace.
- **Changed:** `CG_WORKSPACE` is kept out of the tmux server's own environment, so a session that doesn't set it has none instead of another session's. With cg 1.x the variable is unset and the tmux arguments are unchanged.

## 0.2.0

- **Added:** the terminal's tab title follows the agent's title (`set-titles on`, `#T`), so `/rename` and the conversation title show instead of `cg`.
- **Added:** `allow-passthrough` (`on` on tmux 3.3, `all` on 3.4+ so panes that aren't visible are included), so the agent's desktop notifications (OSC 9 / 777, such as "finished" or "needs input") reach the outer terminal. tmux forwards only sequences in its passthrough format (DCS `tmux;`); a plain OSC 777 is still dropped. tmux 3.2 skips the option.
- **Upgrade:** `tmux.conf` is read when cg's tmux server starts. A server that is already running keeps its settings until every cg session has ended; to apply them now, run `tmux -L cg source-file <extension dir>/tmux.conf`.

## 0.1.0

- **Added:** `launcher` contribution: `cg` / `cg start` start the agent in a new session on cg's own tmux server (`tmux -L cg`; `<agent>-<dir>-<HHMMSS>-<pid>`, current directory) with the bundled `tmux.conf`; inside tmux, without a terminal, or without tmux (with a warning), the agent runs directly.
