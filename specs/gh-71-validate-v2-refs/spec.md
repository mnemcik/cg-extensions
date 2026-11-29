# Spec — #71: the `validate` job doesn't check manifest v2 `skills` or `commands` references

Issue: https://github.com/mnemcik/cg-extensions/issues/71 · Type Bug, priority Medium, size **S** (plan: none). For an S item the validity check below stands in for a separate
`analysis.md` (as in `specs/gh-65-github-digest-skills/`).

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
  In the code (`internal/extension/skills.go`, `readSkill`), S7 and S9 also cover `src` itself being a symbolic
  link and `src` resolving outside the extension through a link above it (a linked `skills/`), and the walk refuses
  a file that isn't regular or whose name has leading or trailing spaces or a backslash.
  cg also rejects at manifest validation a `src` or `executables` path that is absolute or climbs out with `..`, and a
  `src` that is the extension's own directory (`internal/extension/manifest.go`, `validateSkills`, using
  `internal/extension/paths.go`, `CleanSubdir`: spaces trimmed, `\` read as `/`, the path cleaned, then refused if it
  is absolute, names a drive, or is or starts with `..`). The skill's name is the base name of the cleaned `src`
  (`skills/demo/.` is `demo`), and `executables` entries are matched after cleaning. The registry schema expresses
  none of these (it only requires non-empty strings).
- v1 manifests can't declare a non-empty `skills` or `commands`: the registry schema's `allOf` requires
  `"manifest": 2` for either when it has an entry (and the job stops at a schema error before any reference check).
  So the new checks never act on a v1 manifest (an empty list gives them nothing to check).

Every current manifest satisfies all of the above: github-digest's one skill (`skills/github-digest`, `SKILL.md` with
`name: github-digest` and a description, `gh-repo-watch.py` present, no symbolic link, no `SKILL.local.md`), and the
10 `commands` entries of live-runs and shopping (`bin/cg-live`, `bin/cg-shop` exist).

## Changes

Scope as agreed on the issue (Q1 answered **no**): the issue's items plus the `description` length; cg's other
install-time refusals (symbolic links, path rules, file names, a shipped `SKILL.local.md`, duplicate `executables`)
stay with cg and are not checked here.

- **S1** In the `manifests` job's script, after the existing reference check, for each `contributes.commands[]`
  entry: fail when `<extension>/bin/<binary>` doesn't exist or is a directory (cg's own rule). Message:
  `<manifest>: commands[<i>] (<command>): binary missing: bin/<binary>`.
- **S2** For each `contributes.skills[]` entry, with `<dir>` = `<extension>/<src>` and the skill's name = the base
  name of `src` after normalising it (`\` read as `/`, surrounding spaces trimmed, `posixpath.normpath`, so
  `skills/x/` and `./skills/x` both name `x`, as in cg), fail with a message naming the entry
  (`<manifest>: skills[<i>] (<src>): …`) when:
  - **a** `<dir>` doesn't exist or isn't a directory (`src is not a directory`); checks b–d are then skipped;
  - **b** `<dir>` has no `SKILL.md` at its top (`no SKILL.md`); check c is then skipped;
  - **c** `SKILL.md`'s frontmatter can't be read, or its `name` or `description` is wrong:
    - read with cg's delimiter rule: a leading BOM stripped, CRLF read as LF, the first line `---` and a later
      closing line `---`, each allowing trailing spaces or tabs. Fail when the frontmatter is missing or not closed,
      or when reading, decoding (UTF-8) or parsing it raises any exception or gives something other than a mapping
      (`isn't valid YAML`; never a traceback);
    - fail when `name` isn't a string equal to the skill's name (the message gives both values);
    - fail when `description` is missing, isn't a string, is empty (blank, as cg counts it), or is longer than 1024
      characters (code points);
  - **d** an `executables` entry names no regular file under `<dir>` (`os.path.isfile(<dir>/<entry>)`; the message
    names the entry).
  Every failing check for an entry is reported, except where a or b says to skip. PyYAML (`yaml.safe_load`) reads
  YAML 1.1 where cg's yaml.v3 reads 1.2, so an unquoted `name` or `description` can be typed differently:
  `yes`/`no`/`on`/`off`, dates and `1:20` are not strings in PyYAML (CI refuses what cg accepts), while `0o17` and
  `1e3` are strings in PyYAML and numbers in yaml.v3 (CI accepts what cg refuses). A quoted value reads the same in
  both. The PR description lists these as known differences.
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
  3. a skill `src` that doesn't exist, and one that is a file;
  4. a skill directory without `SKILL.md`;
  5. a `SKILL.md` without frontmatter, one not closed, and one whose frontmatter isn't valid YAML or is a list;
  6. a `SKILL.md` whose `name` differs from the directory's base name;
  7. a `SKILL.md` with no `description`, one with an empty one, and one with a description of 1025 characters;
  8. an `executables` entry naming no file.
  And these still pass: a `src` written `skills/github-digest/` or `./skills/github-digest`, and a `SKILL.md` with a
  BOM, CRLF line ends and trailing spaces after `---`.
- **A2** On unchanged `main` plus this change, the job prints `valid` for every one of the 11 manifests and exits 0.
- **A3** v1 manifests are checked exactly as before: the new code reads only `skills` and `commands`, which the
  schema allows in v1 only empty; the existing reference list is unchanged.
- **A4** `git diff origin/main --stat` lists only `.github/workflows/validate.yml` and this `specs/gh-71-validate-v2-refs/`
  folder; within `validate.yml` only the `manifests` job changes (the YAML still parses and every other job is
  byte-identical).
- **A5** How each case in A1 was shown is in the PR description (Q4).

## Questions for the owner (answered)

Agreed on the issue (https://github.com/mnemcik/cg-extensions/issues/71#issuecomment-7256421333) on the spec at
`7f87d2a`, with Q1 changed and this trimmed text agreed with that one change.

- **Q1** Also check cg's other install-time refusals read from the skill's tree (symbolic links, a shipped
  `SKILL.local.md`, non-regular files and names cg can't record, path rules, a `src` of `.`)? **Answer: no**: only the
  issue's items plus the `description` length (1–1024); the rest stays with cg. Validating manifests with cg itself
  in CI, so no rules are duplicated, is a separate follow-up issue.
- **Q2** Check `launcher[].binary` too? **Answer: no, not in this change.**
- **Q3** Require the execute bit on a command binary or a listed executable? **Answer: no** (cg doesn't check it for
  binaries and sets `0755` on listed executables itself).
- **Q4** How is "each new check fails" shown? **Answer: in the PR description**, as a table of the A1 cases with the
  message each printed, from running the job's script locally against broken copies of the repo; the script stays
  inline in `validate.yml`.
- **Q5** Fix the `valid` line going missing after any failure (S4) in this change? **Answer: yes.**
