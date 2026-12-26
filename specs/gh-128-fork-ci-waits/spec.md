# Spec — #128: say that the CI of a PR from a fork can wait for the maintainer

Issue: https://github.com/mnemcik/cg-extensions/issues/128 · Size **S** (plan: none)

## Analysis

The README's Author list says that the author carries a PR until CI is green. Nothing in the README says that on a PR
from a fork, CI can wait until the maintainer starts it. consigliere's CONTRIBUTING says so ("a waiting CI isn't a
stalled PR"). A contributor whose checks don't start can't tell whether something is wrong.

The sentence says "can wait", not "waits": the run on opening can start by itself, as it did on #127.

## Change

- **S1** In `README.md`, "How a PR gets to merge" → "Author", the item "Carries the PR until it is ready to merge"
  gets this at its end: "On a PR from a fork, CI can wait until the maintainer starts it, on opening and after each
  push. A waiting CI isn't a stalled PR, and the author doesn't have to do anything about it."
- Nothing else in the README changes, and no extension does, so no manifest `version` is bumped.

## Acceptance criteria

- **A1** The README has the text of S1 at that place, and the PR changes only `README.md` and this folder.
- **A2** The text doesn't contradict consigliere's CONTRIBUTING ("How a PR gets to merge").

## Alternative

A link to consigliere's CONTRIBUTING instead of the sentence: not chosen, because the reader has to find one sentence
in a long document about another repository.
