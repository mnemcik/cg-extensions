# Spec — #71: the `validate` job doesn't check manifest v2 `skills` or `commands` references

Issue: https://github.com/mnemcik/cg-extensions/issues/71 · Type Bug, priority Medium, size **S** (plan: none).

## Validity check

**The problem is real on `main` @ `ace4d5c`.** The `manifests` job in `.github/workflows/validate.yml` validates each
`*/cg-extension.json` against the registry schema, checks `name` against the directory, then checks that the files a
manifest references exist. It collects references only from `claude-md-sections[].path`, `notes[].src`,
`templates[].src`, `hooks[].wrapper`, `git-hooks[].script` and `gitignore[].path`. Nothing reads `skills` or
`commands`.

Reproduced on a copy of `main` with three breakages at once: `github-digest/skills/github-digest/SKILL.md` deleted,
github-digest's `executables` entry renamed to a file that doesn't exist, and one `shopping` command's `binary`
renamed to one with no file in `bin/`. The job's script prints `valid` for all 11 manifests and exits 0.

**What cg itself requires** (consigliere `main` @ `d960fce`; these are the rules the CI check should mirror):

- `commands`: "`cg <command> …` runs the extension's `bin/<binary>`" (`docs/extensions.md`, contribution point 4).
  cg counts a command only when "that binary exists" (`docs/extensions.md`, Extension commands): `cmd/extension_commands.go`
  `verifiedCommand` stats `<extension>/bin/<binary>` and requires it to exist and not be a directory. A missing binary
  doesn't stop the install; the command then fails at dispatch with "its binary … is missing" on the user's machine.
  cg doesn't check the execute bit.
- `skills`: cg refuses the install (or update, or `cg init`) before anything is written when the skill can't be read
  (consigliere#300 spec, `specs/gh-300-extension-skills/spec.md`, and `docs/extensions.md`, Extension skills,
  "Refused before anything is applied"):
  - **S7** `src` isn't a directory, or has no `SKILL.md` at its top;
  - **S8** `SKILL.md` has no YAML frontmatter, or its `name` differs from the directory's base name, or its
    `description` is missing, empty or longer than 1024 characters;
  - **S9** the skill's directory contains a symbolic link;
  - **S10** an `executables` entry names no file in the skill's directory;
  - **S11** the skill ships a file named `SKILL.local.md` (any case).
  cg also rejects at manifest validation a `src` or `executables` path that is absolute or climbs out with `..`
  (`internal/extension/manifest.go`, `validateSkills`; #300 S6). The registry schema doesn't express that rule (it
  only requires non-empty strings).
- v1 manifests can't declare `skills` or `commands`: the registry schema's `allOf` requires `"manifest": 2` for either
  (and the job stops at a schema error before any reference check). So the new checks never run on a v1 manifest.

Every current manifest satisfies all of the above: github-digest's one skill (`skills/github-digest`, `SKILL.md` with
`name: github-digest` and a description, `gh-repo-watch.py` present, no symbolic link, no `SKILL.local.md`), and the
10 `commands` entries of live-runs and shopping (`bin/cg-live`, `bin/cg-shop` exist).

## Changes

- **S1** In the `manifests` job's script, after the existing reference check, for each `contributes.commands[]`
  entry: fail when `<extension>/bin/<binary>` doesn't exist or is a directory (cg's own rule). Message:
  `<manifest>: commands[<i>] (<command>): binary missing: bin/<binary>`.
- **S2** For each `contributes.skills[]` entry, with `<dir>` = `<extension>/<src>`, fail with one message naming the
  entry (`<manifest>: skills[<i>] (<src>): …`) when:
  - **a** `src` or an `executables` entry is absolute or contains a `..` segment (checked first; the other checks
    for that entry are skipped, so nothing is read outside the extension);
  - **b** `<dir>` isn't a directory (`src is not a directory`), or has no `SKILL.md` at its top (`no SKILL.md`);
  - **c** `SKILL.md` has no frontmatter (first line `---`, closed by a later `---` line), the frontmatter isn't valid
    YAML, its `name` differs from the base name of `src`, or its `description` is missing, not a string, blank, or
    longer than 1024 characters; the message names the field and, for `name`, both values;
  - **d** anything under `<dir>` is a symbolic link (the message names its path);
  - **e** a file directly in `<dir>` is named `SKILL.local.md`, compared without regard to case;
  - **f** an `executables` entry names no regular file under `<dir>` (the message names the entry).
  Every failing check is reported, not only the first (except as in **a**).
- **S3** The job installs PyYAML next to jsonschema (`pip install jsonschema pyyaml`) to parse the frontmatter.
- **S4** A manifest that fails any check is not printed as `valid`. The `valid` line is printed per manifest only when
  that manifest passed (today it is skipped for every manifest after the first failure, because it tests the
  job-wide `failed` flag).
- **S5** Nothing else changes: no other job in `validate.yml`, no other workflow, no extension, no manifest.

## Acceptance criteria

- **A1** Each failure case below, made on a copy of `main` one at a time, makes the job's script exit 1 and print the
  message from S1/S2 naming the manifest and the entry:
  1. a `commands[].binary` with no file in `bin/`;
  2. a `commands[].binary` that is a directory in `bin/`;
  3. a skill `src` that doesn't exist;
  4. a skill `src` that is a file;
  5. a skill directory without `SKILL.md`;
  6. a `SKILL.md` without frontmatter;
  7. a `SKILL.md` whose frontmatter isn't valid YAML;
  8. a `SKILL.md` whose `name` differs from the directory's base name;
  9. a `SKILL.md` with no `description`, and one with a description of 1025 characters;
  10. an `executables` entry naming no file;
  11. a symbolic link inside the skill directory;
  12. a `SKILL.local.md` (and `skill.local.md`) in the skill directory;
  13. a `src` of `../x` and an `executables` entry of `../x`.
- **A2** On unchanged `main` plus this change, the job prints `valid` for every one of the 11 manifests and exits 0.
- **A3** v1 manifests are checked exactly as before: the new code reads only `skills` and `commands`, which the
  schema forbids in v1; the existing reference list is unchanged.
- **A4** `git diff origin/main --stat` lists only `.github/workflows/validate.yml` and this `specs/gh-71-validate-v2-refs/`
  folder; within `validate.yml` only the `manifests` job changes (the YAML still parses and every other job is
  byte-identical).
- **A5** How each case in A1 was shown is in the PR description (see Q4).

## Questions for the owner

- **Q1** The issue names four checks (`src` exists with a `SKILL.md`, `executables` name files, `name` equals the
  directory, `commands[].binary`). Should the job also check the other install-time refusals cg reads from the skill's
  tree: the `description` (rest of S8), symbolic links (S9), a shipped `SKILL.local.md` (S11), and a `src` /
  `executables` path leaving its directory (#300 S6)? **Proposed: yes (S2 a, c, d, e).** They are all failures a user
  would hit at install, they come from the same directory walk and frontmatter parse, and they keep the job's rule
  "what CI passes, cg installs" for a skill. The path rule also keeps the check from reading outside the extension.
  Not checked (left to cg): rules that depend on the workspace or other extensions (skill names clashing, framework
  skill names for the `claude` target), the skill-name format and duplicate skills (cg's manifest validation; a wrong
  name already fails S2c unless `SKILL.md` repeats it), notes or templates placed inside a skill directory, and the
  local-file block (a warning in cg, not a failure).
- **Q2** Should the `launcher[].binary` reference (v1 and v2; used by tmux) be checked the same way as
  `commands[].binary`? It has the same gap but isn't in the issue. **Proposed: no, not in this change**; a follow-up
  issue if you want it, so this one stays v2-only as the issue states.
- **Q3** Should the job require the execute bit on a command binary or a listed executable? **Proposed: no.** cg
  doesn't check it for binaries (it stats the file only) and sets `0755` on listed executables itself when it
  installs them.
- **Q4** How is "each new check fails" shown? The `manifests` job has no test suite (the extension test suites live in
  each extension's `tests/`). **Proposed: in the PR description**, as a table of the A1 cases with the message each
  printed, produced by running the job's script locally against broken copies of the repo (the script is kept
  inline in `validate.yml`). Alternative: move the script to a file under `.github/` with a fixture test run by the
  job, which guards against regressions but changes the job's shape for an S item.
- **Q5** S4 fixes a small existing defect in the same script (the `valid` line goes missing after any failure). Keep
  it in this change? **Proposed: yes**; it changes only what is printed (the exit code was already right), and
without it a broken manifest early in the list hides which later manifests passed.
