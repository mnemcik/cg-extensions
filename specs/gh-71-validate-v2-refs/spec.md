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

- **S1** In the `manifests` job's script, after the existing reference check, for each `contributes.commands[]`
  entry: fail when `<extension>/bin/<binary>` doesn't exist or is a directory (cg's own rule). Message:
  `<manifest>: commands[<i>] (<command>): binary missing: bin/<binary>`.
- **S2** For each `contributes.skills[]` entry, fail with a message naming the entry
  (`<manifest>: skills[<i>] (<src>): …`) when any of the following holds. The checks follow cg's own code (cited
  above), so what CI passes, cg's skill read accepts:
  - **a** *Paths.* `src` and each `executables` entry are cleaned as cg's `CleanSubdir` does (trim the characters Go's
    `unicode.IsSpace` treats as space, `\` → `/`, `posixpath.normpath`). Fail when the result is absolute, names a
    drive (`C:`), or is `..` or starts with `../` (a name like `..notes.md` is fine); and,
    for `src`, when it is `.` (the extension's own directory); and, for `executables`, when two entries clean to the
    same path (the later entry is reported as listed twice, as in cg). When `src` fails, checks b–e are skipped for the entry; an `executables` entry that
    fails here is not checked again in e.
    The skill's name is the base name of the cleaned `src`; `<dir>` is `<extension>/<cleaned src>`.
  - **b** *The directory.* Fail when `<dir>` doesn't exist or isn't a directory (`src is not a directory`), is itself
    a symbolic link, or resolves outside the extension's directory through a link above it: `os.path.realpath` of
    both `<dir>` and the extension's directory, compared by whole path components (`os.path.commonpath`), as cg's
    `withinDir` does, so a checkout under a linked directory (macOS `/tmp`) still passes. When b
    fails, checks c–e are skipped for the entry.
  - **c** *The files.* Walking `<dir>` without following links: fail for every entry that is a symbolic link (file or
    directory; the message names its path), every entry that isn't a regular file or directory, every file whose
    path relative to `<dir>` (slash form) contains a backslash or changes under the S2a cleaning or fails it (cg's
    rule: `CleanSubdir(rel)` must equal `rel`, so for example a leading or trailing space on the whole relative
    path), and a file directly in `<dir>` named `SKILL.local.md` in any case (only at the top, as in cg).
  - **d** *`SKILL.md`.* Fail when there is no `SKILL.md` at the top of `<dir>`; otherwise, with cg's delimiter rule
    (a leading BOM stripped, CRLF read as LF, the first line `---` and a later closing line `---`, each allowing
    trailing spaces or tabs), fail when the frontmatter is missing or not closed, isn't valid YAML, has a duplicate
    key, or isn't a mapping; when `name` isn't a string equal to the skill's name (the message gives both values);
    or when `description` isn't a string, is blank, or is longer than 1024 characters (code points). The message
    names the field.
  - **e** *Executables.* Fail for each `executables` entry whose cleaned path names no regular file under `<dir>`
    (the message names the entry).
  Every failing check for an entry is reported, except where a or b says to skip. Any exception raised while reading,
  decoding (UTF-8) or parsing `SKILL.md` is reported as "isn't valid YAML" (never a traceback); a duplicate key keeps
  its own message. PyYAML (`yaml.safe_load`, with a loader that
  refuses duplicate keys) reads YAML 1.1 where cg's yaml.v3 reads 1.2, so unquoted scalars anywhere in the frontmatter
  can be typed differently. Examples: `yes`/`no`/`on`/`off`, dates and `1:20` are not strings in PyYAML, so CI refuses
  such a `name` or `description`, and an invalid date or keys `yes:` and `true:` (both `True`, so a duplicate) fail
  the whole frontmatter, where cg accepts them; `0o17` and `1e3` are strings in PyYAML and numbers in yaml.v3, so CI
  accepts such a `name` or `description` where cg refuses it. A quoted value reads the same in both. The PR
  description lists these as known differences.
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
  4. a skill `src` that is a symbolic link to a directory, and one under a linked parent directory that points outside
     the extension;
  5. a `src` of `../x`, of `/x` and of `.`, and an `executables` entry of `../x`;
  6. a skill directory without `SKILL.md`;
  7. a `SKILL.md` without frontmatter, one not closed, and one whose frontmatter isn't valid YAML, has a duplicate
     key, or is a list;
  8. a `SKILL.md` whose `name` differs from the directory's base name;
  9. a `SKILL.md` with no `description`, and one with a description of 1025 characters;
  10. an `executables` entry naming no file;
  11. a symbolic link to a file, and one to a directory, inside the skill directory;
  12. a `SKILL.local.md` (and `skill.local.md`) at the top of the skill directory;
  13. a file in the skill directory whose name ends in a space, and a file `f.md` in a top-level directory whose name
      starts with a space (` sub/f.md`: cg refuses the whole relative path);
  14. two `executables` entries that clean to the same path (`x.py` and `./x.py`).
  And these still pass: a `src` written `skills/github-digest/` or `./skills/github-digest`, a `SKILL.md` with a
  BOM, CRLF line ends and trailing spaces after `---`, a file named `..notes.md` in the skill, and a nested file with
  a leading space in its own name (`sub/ f.md`, which cg accepts).
- **A2** On unchanged `main` plus this change, the job prints `valid` for every one of the 11 manifests and exits 0.
- **A3** v1 manifests are checked exactly as before: the new code reads only `skills` and `commands`, which the
  schema allows in v1 only empty; the existing reference list is unchanged.
- **A4** `git diff origin/main --stat` lists only `.github/workflows/validate.yml` and this `specs/gh-71-validate-v2-refs/`
  folder; within `validate.yml` only the `manifests` job changes (the YAML still parses and every other job is
  byte-identical).
- **A5** How each case in A1 was shown is in the PR description (see Q4).

## Questions for the owner

- **Q1** The issue names four checks (`src` exists with a `SKILL.md`, `executables` name files, `name` equals the
  directory, `commands[].binary`). Should the job also check the other install-time refusals cg reads from the skill's
  tree: the `description` (rest of S8), symbolic links (S9, including `src` itself and a link above it), a shipped
  `SKILL.local.md` (S11), non-regular files and file names cg can't record, frontmatter cg can't read, and a `src` /
  `executables` path leaving its directory or a `src` of `.` (#300 S6)? **Proposed: yes (all of S2).** They are all failures a user
  would hit at install, they come from the same directory walk and frontmatter parse, and they keep the job's rule
  "what CI passes, cg installs" for a skill. The path and link rules also keep the check from reading outside the extension.
  Known difference: the YAML 1.1 reading in S2 (unquoted scalars that look like bools, dates or numbers).
  Not checked (left to cg): rules that depend on the workspace or other extensions (skill names clashing, framework
  skill names for the `claude` target), the skill-name format and duplicate skills (cg's manifest validation; a wrong
  name already fails S2d unless `SKILL.md` repeats it), notes or templates placed inside a skill directory, and the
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
