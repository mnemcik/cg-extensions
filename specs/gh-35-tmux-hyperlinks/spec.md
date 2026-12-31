# Spec — #35: hyperlinks in agent output are clickable inside cg's tmux sessions

Issue: https://github.com/mnemcik/cg-extensions/issues/35 · Size **S** (plan: none)

## Analysis

**Cause, confirmed.** tmux passes an OSC 8 hyperlink on to the outer terminal only when the `hyperlinks` feature is on
for that terminal; otherwise it drops the link and keeps the text. The bundled `tmux.conf` turns on only `RGB`. tmux
turns `hyperlinks` on by itself for the terminals it recognises by the name they report (iTerm2, WezTerm, foot, ghostty
and a few more, depending on the tmux version). In every other terminal, the link is lost.

Measured with real tmux in Linux containers: a client attached through a pseudo-terminal, a pane that prints a link,
and a look at what tmux sent to the client.

| tmux | outer terminal | today | with the entry of S1 |
|---|---|---|---|
| 3.2a | any | link dropped | link dropped, no error, `RGB` still on |
| 3.4, 3.8b | not recognised | link dropped | link passed on |
| 3.4, 3.8b | reports itself as iTerm2 | link passed on | not measured |
| 3.4 | reports itself as WezTerm | link dropped | not measured |
| 3.8b | reports itself as WezTerm | link passed on | not measured |

The feature exists since tmux 3.4. Older versions ignore the unknown name.

**A running server** needs two steps: tmux works out a terminal's features when it attaches. After `source-file` alone,
a terminal that was already attached still got no link; after it attached again, it did (3.4 and 3.8b).

**A terminal without OSC 8 support** gets the sequence too, as it does without tmux. Terminals are expected to ignore
an OSC they don't know.

**Not verified:** that a click opens the link. That needs a person at a real terminal (see "Check by the owner").

## Change

- **S1** `tmux/tmux.conf` gets an entry of its own, by index as the others, after the one for `RGB`:
  `set -g terminal-features[101] "*:hyperlinks"`, with a comment that says what it does, that it needs tmux 3.4, and
  that older versions ignore it.
- **S2** `tmux/README.md` says:
  - links in the agent's output reach the terminal on tmux 3.4 and later;
  - after an update, a running server needs `source-file`, and an attached terminal then has to detach and attach again
    before links work.
- **S3** Version 0.4.1 in `tmux/cg-extension.json`, with a CHANGELOG entry that has the upgrade steps of S2.
- **S4** After the merge, a pull request in cg-extensions-registry sets the `tmux` entry's `latestVersion` (now `0.2.0`)
  to `0.4.1`.

`bin/cg-tmux`, the contribution points and the minimum tmux version (3.2) stay as they are.

## Acceptance criteria

- **A1** On tmux 3.4 and later, a link printed in a pane of a server with the bundled `tmux.conf` reaches an attached
  terminal that tmux doesn't recognise: the client's output holds the OSC 8 sequence with the URL. A test in
  `tmux/tests/run.sh` checks it with the real tmux, and fails without S1.
- **A2** On tmux 3.2 and 3.3, the bundled `tmux.conf` loads without an error, and the link's text still shows.
- **A3** Sourcing `tmux.conf` twice on a running server leaves one `*:hyperlinks` and one `*:RGB` entry, and tmux's own
  entries as they were.
- **A4** The README and the CHANGELOG name both steps for a running server.

## Check by the owner

Not covered by the tests: a click in the real terminal, and that the agent writes OSC 8 links inside tmux at all.

## Alternatives

- **`hyperlinks` in the `RGB` entry** (`*:RGB:hyperlinks`): works the same. Not chosen, because one entry per feature
  keeps the comment, the test and a later change of one apart from the other.
- **A list of terminals known to support OSC 8:** has to be kept up to date, and a terminal missing from it loses its
  links without a word, which is this bug.
- **Settings of the user's own (#37):** a workaround each user would have to find.
