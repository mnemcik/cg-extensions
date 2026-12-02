"""Validate reminder fixtures against schema/reminder.schema.json (spec L6).

Usage: python3 schema_check.py SCHEMA FILE...
Prints "<file> valid" or "<file> invalid: <first error>" per file; exit 0.

Each file's frontmatter is converted to JSON by the subset rule, not with a
type-resolving YAML loader: every scalar is its source text (a bare token as
written; a double-quoted string with its quotes removed and \\" and \\\\
decoded) and areas is an array of strings. Only files inside the subset are
given to this script; files outside it are checked against cg remind lint only.
"""
import json
import sys

from jsonschema import Draft202012Validator, FormatChecker


def scalar(raw):
    raw = raw.strip()
    if raw.startswith('"'):
        out, i = [], 1
        while i < len(raw):
            c = raw[i]
            if c == "\\":
                out.append(raw[i + 1])
                i += 2
                continue
            if c == '"':
                break
            out.append(c)
            i += 1
        return "".join(out)
    return raw


def frontmatter(path):
    with open(path, encoding="utf-8", newline="") as f:
        lines = f.read().replace("\r\n", "\n").split("\n")
    assert lines[0].rstrip() == "---", path
    data = {}
    for line in lines[1:]:
        if line.rstrip() == "---":
            return data
        if not line.strip():
            continue
        key, _, value = line.partition(":")
        value = value.strip()
        if key == "areas":
            inner = value[1:-1].strip()
            data[key] = [e.strip() for e in inner.split(",")] if inner else []
        else:
            data[key] = scalar(value)
    raise AssertionError(f"{path}: frontmatter not closed")


def main():
    schema = json.load(open(sys.argv[1]))
    Draft202012Validator.check_schema(schema)
    validator = Draft202012Validator(schema, format_checker=FormatChecker())
    for path in sys.argv[2:]:
        errors = sorted(validator.iter_errors(frontmatter(path)), key=str)
        if errors:
            print(f"{path} invalid: {errors[0].message}")
        else:
            print(f"{path} valid")


main()
