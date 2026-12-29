"""Tests for bin/cg-usage. The numbers in brackets are the acceptance criteria
of specs/gh-97-usage-record/spec.md."""
import contextlib
import fcntl
import gzip
import importlib.machinery
import importlib.util
import io
import itertools
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import unittest
import unittest.mock
from datetime import datetime, timedelta, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
PROGRAM = os.path.join(HERE, "..", "bin", "cg-usage")
HOOK = os.path.join(HERE, "..", "hooks", "usage-collect.sh")
SID = "11111111-2222-3333-4444-555555555555"
OPUS, HAIKU = "claude-opus-5-6", "claude-haiku-5-5"

loader = importlib.machinery.SourceFileLoader("cg_usage", PROGRAM)
cg_usage = importlib.util.module_from_spec(importlib.util.spec_from_loader("cg_usage", loader))
loader.exec_module(cg_usage)


class Log:
    """A made-up log. Its clock starts at 10:00 and moves only when told to, and one second with each request."""

    numbers = itertools.count()

    def __init__(self):
        self.lines, self.now = [], datetime(2026, 12, 1, 10, tzinfo=timezone.utc)

    def wait(self, **by):
        self.now += timedelta(**by)
        return self

    def add(self, **entry):
        entry.setdefault("uuid", "u{}".format(next(self.numbers)))
        entry.setdefault("timestamp", self.now.strftime("%Y-%m-%dT%H:%M:%S.000Z"))
        return self.raw(json.dumps(entry))

    def raw(self, line):
        self.lines.append(line)
        return self

    def user(self, content="hello", **entry):
        return self.add(type="user", message={"role": "user", "content": content}, **entry)

    def request(self, rid, content=None, model=OPUS, w5=0, w1=0, read=0, inp=0, out=0, think=0, speed="standard", usage=None, **entry):
        self.wait(seconds=1)
        if usage is None:
            usage = {"input_tokens": inp, "cache_creation_input_tokens": w5 + w1, "cache_read_input_tokens": read, "output_tokens": out,
                     "output_tokens_details": {"thinking_tokens": think}, "speed": speed,
                     "cache_creation": {"ephemeral_5m_input_tokens": w5, "ephemeral_1h_input_tokens": w1}}
        return self.add(type="assistant", message={"id": rid, "model": model, "content": content or [], "usage": usage}, **entry)

    def bash(self, rid, command, result="", error=False):
        """A request that runs a command, and the command's result."""
        call = "toolu_" + rid
        self.request(rid, [{"type": "tool_use", "id": call, "name": "Bash", "input": {"command": command}}], inp=1)
        self.wait(seconds=1)
        return self.user([{"type": "tool_result", "tool_use_id": call, "content": result, "is_error": error}])

    def set_context(self, rid, project, area="tools"):
        return self.bash(rid, "cg session set-context --area {} --project {}".format(area, project),
                         "Session badge set: [{}/{}] (/w/x.json)".format(area, project))


class Case(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory(prefix="cg-usage-test.")
        self.addCleanup(folder.cleanup)
        self.config = os.path.realpath(folder.name)
        self.project = os.path.join(self.config, "projects", "-w")
        os.makedirs(self.project)

    def write(self, log, sid=SID, agent=None, kind=None):
        path = os.path.join(self.project, sid + ".jsonl")
        if agent:
            path = os.path.join(self.project, sid, "subagents", agent + ".jsonl")
            os.makedirs(os.path.dirname(path), exist_ok=True)
            if kind:
                with open(path[:-len("jsonl")] + "meta.json", "w", encoding="utf-8") as meta:
                    json.dump({"agentType": kind, "description": "MARKER"}, meta)
        with open(path, "w", encoding="utf-8") as f:
            f.write("".join(line + "\n" for line in log.lines))
        return path

    def run_usage(self, *args, code=0, **env):
        environment = {k: v for k, v in os.environ.items() if k not in ("CG_SESSION_ID", "CLAUDE_CODE_SESSION_ID")}
        environment.update(CLAUDE_CONFIG_DIR=self.config, **env)
        done = subprocess.run([sys.executable, PROGRAM, "session", *args], env=environment, capture_output=True, encoding="utf-8")
        self.assertEqual(done.returncode, code, done.stdout + done.stderr)
        self.assertNotIn("Traceback", done.stderr)
        return done.stdout if code == 0 else done.stderr

    def text(self, log=None):
        if log:
            self.write(log)
        return self.run_usage(SID)

    def json(self, log=None):
        if log:
            self.write(log)
        return json.loads(self.run_usage(SID, "--json"))

    def projects(self, log=None):
        return {p["project"]: p["requests"] for p in self.json(log)["projects"]}


class Requests(Case):
    def test_request_over_three_lines(self):  # [1]
        log = Log().user()
        log.request("m1", [{"type": "thinking", "thinking": "x" * 500}], inp=1, out=10)
        log.request("m1", [{"type": "text", "text": "a" * 100}], inp=1, out=20)
        log.request("m1", [{"type": "tool_use", "id": "t", "name": "Bash", "input": {}}], inp=5, w1=7, read=9, out=112, think=10)
        shown = self.json(log)
        self.assertEqual(shown["requests"], 1)
        tokens = shown["tokens"]
        self.assertEqual((tokens["input"], tokens["cache_write_1h"], tokens["cache_read"], tokens["output"], tokens["thinking"]),
                         (5, 7, 9, 112, 10))
        self.assertEqual((tokens["text"], tokens["tool_calls"]), (96, 6))  # 102 tokens over 100 and 6 characters

    def test_tool_calls_of_all_lines(self):  # [1]
        log = Log().user()
        for _ in range(3):
            log.request("m1", [{"type": "tool_use", "name": "Bash", "input": {}}], out=36)
        log.request("m1", [{"type": "text", "text": "x" * 18}], out=36)
        self.assertEqual(self.json(log)["tokens"]["tool_calls"], 18)

    def test_thinking_without_a_count(self):
        parts = [{"type": "thinking", "thinking": ""}, {"type": "text", "text": "abc"}]
        tokens = self.json(Log().user().request("m1", parts, usage={"output_tokens": 90}))["tokens"]
        self.assertEqual((tokens["text"], tokens["other_output"]), (0, 90))
        tokens = self.json(Log().user().request("m1", parts, out=90))["tokens"]
        self.assertEqual((tokens["text"], tokens["other_output"]), (90, 0))
        tokens = self.json(Log().user().request("m1", parts[1:], usage={"output_tokens": 90}))["tokens"]
        self.assertEqual((tokens["text"], tokens["other_output"]), (90, 0))

    def test_first_lines_without_tokens(self):  # [1]
        thinking, text = {"type": "thinking", "thinking": ""}, {"type": "text", "text": "abc"}
        tool = {"type": "tool_use", "id": "t", "name": "abc", "input": {}}  # five characters, with its {}
        none = {"output_tokens": 0}
        log = Log().user().request("m1", [thinking], usage=none).request("m1", [text], usage={"output_tokens": 90})
        tokens = self.json(log)["tokens"]
        self.assertEqual((tokens["text"], tokens["other_output"]), (0, 90))
        log = Log().user().request("m1", [text], usage=none).request("m1", [text], usage=none).request("m1", [tool], out=110)
        shown = self.json(log)
        self.assertEqual((shown["tokens"]["text"], shown["tokens"]["tool_calls"], shown["requests"]), (60, 50, 1))

    def test_synthetic_and_lines_without_tokens(self):  # [1]
        log = Log().user().request("m1", inp=1).request("s1", model="<synthetic>", inp=50).request("m2", usage={"input_tokens": 0})
        shown = self.json(log)
        self.assertEqual((shown["requests"], shown["unread"]["lines"]), (1, 0))

    def test_a_repeated_line_counts_once(self):
        log = Log().user().request("m1", [{"type": "text", "text": "abcd"}], inp=1, out=10)
        log.request("m1", [{"type": "tool_use", "name": "Bash", "input": {}}], inp=1, out=10)
        once = self.json(log)["tokens"]
        self.assertEqual(self.json(log.raw(log.lines[1]))["tokens"], once)

    def test_subagents(self):  # [3]
        self.write(Log().user().set_context("m1", "alpha").wait(minutes=10).set_context("m2", "beta"))
        self.write(Log().wait(minutes=5).user().request("s1", inp=1, w1=1000), agent="agent-a", kind="reviewer")
        self.write(Log().wait(minutes=20).request("s2", inp=1), agent="deeper/agent-b", kind="Explore")
        shown = self.json()
        self.assertEqual({s["type"]: s["requests"] for s in shown["subagents"]}, {"reviewer": 1, "Explore": 1})
        self.assertEqual({p["project"]: p["requests"] for p in shown["projects"]}, {"alpha": 3, "beta": 1})
        self.assertEqual(shown["context"]["largest_request"], 1)
        self.assertIn(" · subagents 100%\n", self.text())

    def test_subagent_that_starts_with_a_copy(self):
        self.write(Log().user().request("m1", inp=1, out=10))
        self.write(Log().request("m1", inp=1, out=10).request("s1", inp=1), agent="agent-a", kind="fork")
        self.write(Log().request("s1", inp=1), agent="agent-b", kind="fork")
        shown = self.json()
        self.assertEqual((shown["requests"], shown["subagents"][0]["requests"]), (2, 1))

    def test_subagent_lines_in_the_main_log(self):
        log = Log().user().request("m1", inp=1).user("<task-notification>", isSidechain=True)
        log.request("s1", w1=5000, isSidechain=True).request("s2", inp=1, isSidechain=True).request("m2", inp=1)
        self.write(log)
        self.write(Log().request("s1", w1=5000), agent="agent-a", kind="Explore")
        shown = self.json()
        self.assertEqual({s["type"]: s["requests"] for s in shown["subagents"]}, {"Explore": 1, "(unknown)": 1})
        self.assertEqual((shown["context"]["largest_request"], shown["short_wakes"]["count"]), (1, 0))

    def test_subagent_without_a_type(self):
        self.write(Log().user().request("m1", inp=1))
        self.write(Log().request("s1", inp=1), agent="agent-a")
        self.assertEqual(self.json()["subagents"][0]["type"], "(unknown)")


class Projects(Case):
    def test_two_projects(self):  # [2]
        log = Log().user().request("m0", inp=1).set_context("m1", "alpha").request("m2", inp=1).set_context("m3", "beta").request("m4", inp=1)
        self.assertEqual(self.projects(log), {"alpha": 4, "beta": 1})
        self.assertEqual(self.json()["projects"][0]["area"], "tools")

    def test_calls_that_do_not_count(self):  # [2]
        good = "cg session set-context --area tools --project other"
        done = "Session badge set: [tools/other] (/w/x.json)"
        cases = {
            "failed": (good, "Error: not in a workspace", True),
            "failed, the next command fine": (good + "; true", "Error: not in a workspace", False),
            "double quotes": ('echo "\n' + good + '\n"', done, False),
            "single quotes": ("echo '\n" + good + "\n'", done, False),
            "here-document": ("cat <<EOF\n" + good + "\nEOF", done, False),
            "here-document, quoted delimiter": ("cat > x <<-'EOF'\n" + good + "\n\tEOF\ntrue", done, False),
            "here-document in quotes": ('git commit -m "$(cat <<\'EOF\'\nsay "hi\n' + good + '\nEOF\n)"', done, False),
            "comment": ("# x\n# ; " + good, done, False),
            "help": (good + " --help", "", False),
            "very deep": ("$(" * 5000 + "\n" + good, done, False),
            "an argument": ("echo " + good, done, False),
            "invalid project": ("cg session set-context --area tools --project Other", done, False),
            "invalid area": ("cg session set-context --area 'a,,b' --project other", done, False),
            "a variable": ('cg session set-context --area tools --project "$P"', done, False),
            "device name": ("cg session set-context --area tools --project nul.txt", done, False),
            "no project": ("cg session set-context --worktree /w", done, False),
        }
        for name, (command, result, error) in cases.items():
            with self.subTest(name):
                log = Log().user().set_context("m1", "alpha").bash("m2", command, result, error).request("m3", inp=1)
                self.assertEqual(self.projects(log), {"alpha": 3})

    def test_calls_that_count(self):
        plain = "cg session set-context --area tools --project other"
        done = "Session badge set: [tools/other] (/w/x.json)"
        cases = {
            "after a cd": ("cd /w && " + plain, done, False),
            "equals, path, quotes": ("X=1 /usr/bin/cg --no-auto-update session set-context --area='tools' --project=\"other\" 2>&1 | cat", done, False),
            "after a here-document": ("cat <<EOF\nit's\nEOF\n" + plain, done, False),
            "after a commit message": ('git commit -m "$(cat <<\'EOF\'\nsay "hi\nEOF\n)" && ' + plain, done, False),
            "after an escaped quote": ("echo $'it\\'s' && " + plain, done, False),
            "over two lines": ("cg session set-context \\\n  --area tools \\\n  --project other", done, False),
            "a later command fails": (plain + "; false", done + "\ncat: x", True),
            "output elsewhere": (plain + " >/dev/null", "", False),
            "in a $( )": ("x=$(" + plain + ")", "", False),
            "in a group": ("(cd /w; " + plain + ")", done, False),
            "in an if": ("if " + plain + "; then true; fi", done, False),
            "after arithmetic": ("((x = 1<<2))\nfor ((i=0;i<(1<<3);i++)); do :; done\ny=$((1<<2))\n" + plain, done, False),
            "after quoted arithmetic": ('echo "$((1<<2))" "$(( (1<<2) + 1 ))"\n' + plain, done, False),
            "after nested groups": ("((true); true)\n" + plain + "\necho $((1))", done, False),
            "after an unclosed group": ("((x\n" + plain, done, False),
            "after a redirection": ("2>/dev/null >x " + plain, "", False),
            "after a here-document with CRLF": ("cat <<EOF\r\nx\r\nEOF\r\n" + plain, done, False),
            "in a case": ("case x in\nx) " + plain + ";;\nesac", done, False),
        }
        for name, (command, result, error) in cases.items():
            with self.subTest(name):
                self.assertEqual(self.projects(Log().user().bash("m2", command, result, error)), {"other": 1})

    def test_a_long_command_takes_no_time(self):
        call = "cg session set-context --area a --project p"
        for part, times in (("((a);a)\n", 100_000), ("((1))\n", 100_000), ('"$((1))" ', 100_000), ("if ", 100_000), ("A=1 ", 100_000), ("a", 500_000)):
            with self.subTest(part):
                start = time.process_time()
                self.assertEqual(cg_usage.set_context_calls(part * times + "\n" + call), [("p", "a")])
                self.assertLess(time.process_time() - start, 5)

    def test_several_areas(self):
        log = Log().user().bash("m1", "cg session set-context --area 'tools, web' --project other", "Session badge set: [tools, web/other] (x)")
        self.assertEqual(self.json(log)["projects"][0]["area"], "tools,web")

    def test_calls_of_subagents(self):
        call = [{"type": "tool_use", "id": "t", "name": "Bash", "input": {"command": "cg session set-context --area a --project other"}}]
        result = [{"type": "tool_result", "tool_use_id": "t", "content": "Session badge set: [a/other] (x)"}]
        self.write(Log().user().set_context("m1", "alpha").request("s1", call, inp=1, isSidechain=True).user(result, isSidechain=True)
                   .user(result).request("m2", inp=1))
        self.write(Log().user().request("s2", call, inp=1).user(result).request("s3", inp=1), agent="agent-a", kind="x")
        self.assertEqual(self.projects(), {"alpha": 5})

    def test_no_call(self):
        self.assertEqual(self.projects(Log().user().request("m1", inp=1)), {"(none)": 1})
        self.assertIn(" · (none) · ", self.text())


class Findings(Case):
    """[4]: each finding at its threshold and not just below it. Opus 5.6: a 1-hour write costs $8 and output $20 per million."""

    def finding(self, log):
        shown = self.json(log)
        self.assertEqual(sum(line.startswith("finding: ") for line in self.text().splitlines()), len(shown["findings"]))
        return shown["findings"]

    def idle(self, written=125_000, minutes=56, read=0, other=0, compact=False):
        log = Log().user().request("m0", inp=1)
        if other:
            log.request("m1", [{"type": "tool_use", "name": "x", "input": {}}], out=other)
        log.wait(minutes=minutes)
        if compact:
            log.add(type="system", subtype="compact_boundary")
        return log.user().request("m9", w1=written, read=read)

    def test_idle_rewrite_dollar(self):
        self.assertEqual(self.finding(self.idle()), ["idle_rewrites"])  # $1.00
        self.assertIn("finding: 1 idle rewrite, $1.00 (100%)", self.text())
        self.assertEqual(self.finding(self.idle(124_999)), [])

    def test_idle_rewrite_share(self):
        # $1.50 is 15% of $10; the first request costs $0.000004.
        self.assertEqual(self.finding(self.idle(187_500, other=424_999)), ["idle_rewrites"])
        self.assertEqual(self.finding(self.idle(187_500, other=425_001)), [])

    def test_exactly_15_percent(self):
        log = Log().user().request("m0", [{"type": "tool_use", "name": "x"}], inp=5, out=424_999).wait(hours=1).request("m1", w1=187_500)
        self.assertEqual(self.finding(log), ["idle_rewrites"])
        self.assertEqual(self.json()["cost"]["total"], 10)

    def test_idle_rewrite_rules(self):
        def count(**how):
            return self.json(self.idle(**how))["idle_rewrites"]["count"]
        self.assertEqual(count(), 1)
        self.assertEqual((count(written=40_001), count(written=40_000)), (1, 0))
        self.assertEqual((count(written=70_001, read=30_000), count(written=70_000, read=30_000)), (1, 0))
        self.assertEqual(count(compact=True), 0)

    def test_idle_rewrite_after_55_minutes(self):
        for wait, count in ((3299, 0), (3300, 1)):  # and the second that a request takes
            log = Log().user().request("m0", inp=1).wait(seconds=wait).request("m1", w1=50_000)
            self.assertEqual(self.json(log)["idle_rewrites"]["count"], count)

    def test_gap_starts_at_the_last_line_of_the_request_before(self):
        log = Log().user().request("m0", inp=1).wait(minutes=10).request("m0", inp=1).wait(minutes=50).request("m1", w1=50_000)
        self.assertEqual(self.json(log)["idle_rewrites"]["count"], 0)

    def test_a_request_starts_at_its_first_line(self):  # R5, R7
        none = {"output_tokens": 0}
        log = Log().user().request("m0", inp=1).wait(minutes=50).request("m1", usage=none).wait(minutes=10).request("m1", w1=50_000)
        self.assertEqual(self.json(log)["idle_rewrites"]["count"], 0)
        log = Log().user().request("m0", inp=1).wait(minutes=56).request("m1", usage=none).request("m1", w1=50_000)
        self.assertEqual(self.json(log)["idle_rewrites"]["count"], 1)
        call = [{"type": "tool_use", "id": "t", "name": "Bash", "input": {"command": "cg session set-context --area a --project beta"}}]
        log = Log().user().set_context("m1", "alpha").request("m2", call, usage=none).wait(seconds=9).request("m2", inp=1)
        log.user([{"type": "tool_result", "tool_use_id": "t", "content": ""}]).request("m3", inp=1)
        self.assertEqual(self.projects(log), {"alpha": 2, "beta": 1})

    def test_a_compaction_excuses_only_the_next_request(self):
        log = self.idle(compact=True).wait(minutes=56).request("m10", w1=50_000)
        self.assertEqual(self.json(log)["idle_rewrites"]["count"], 1)

    def wake(self, requests=5, written=25_000):
        """A wake whose requests each run a tool, after which a skill's text and a meta line follow."""
        log = Log().user().request("m0", inp=1).user("<task-notification>x")
        for k in range(requests):
            log.request("w{}".format(k), w1=written).user([{"type": "tool_result", "tool_use_id": "t", "content": "x"}])
            log.user("Base directory for this skill: /x").user("x", isMeta=True)
        return log

    def test_short_wake(self):
        self.assertEqual(self.finding(self.wake()), ["short_wakes"])  # $1.00
        self.assertIn("finding: 1 short wake, $1.00 (100%)", self.text())
        self.assertEqual(self.finding(self.wake(written=24_999)), [])
        self.assertEqual(self.finding(self.wake(requests=6)), [])

    def test_what_a_wake_is(self):
        def count(start, **entry):
            return self.json(Log().user().request("m0", inp=1).user(start, **entry).request("m1", inp=1))["short_wakes"]["count"]
        self.assertEqual(count('Another session wrote:\n<cross-session-message from="x">'), 1)
        self.assertEqual(count([{"type": "text", "text": "<agent-message >"}]), 1)
        self.assertEqual(count("x" * 400 + "<agent-message >"), 0)
        self.assertEqual(count("please go on"), 0)
        self.assertEqual(count("<task-notification>", isMeta=True), 0)

    def test_a_compaction_does_not_split_a_wake(self):
        log = self.wake(requests=4).add(type="system", subtype="compact_boundary").user("This session goes on", isCompactSummary=True)
        for k in range(4):
            log.request("after{}".format(k), w1=25_000)
        shown = self.json(log)
        self.assertEqual((shown["short_wakes"]["count"], shown["context"]["compactions"]), (0, 1))

    def test_a_wake_costs_its_own_requests_only(self):
        self.write(self.wake(requests=1, written=1000))
        self.write(Log().wait(seconds=3).request("s1", w1=900_000), agent="agent-a", kind="x")
        self.assertAlmostEqual(self.json()["short_wakes"]["cost"], 0.008)

    def test_large_context(self):
        # A read costs $0.20 per million, so $1 is 5,000,000 tokens above the 200,000 of each request.
        def log(last):
            made = Log().user()
            for k in range(6):
                made.request("m{}".format(k), read=1_000_000)
            return made.request("m9", read=last)
        self.assertEqual(self.finding(log(400_000)), ["large_context"])
        self.assertEqual(self.finding(log(399_999)), [])
        self.assertEqual(self.json(Log().user().request("m1", w1=300_000, read=200_000))["large_context"]["tokens"], 0)

    def test_text_output(self):
        def log(out):
            return Log().user().request("m1", [{"type": "text", "text": "abc"}], out=out)
        self.assertEqual(self.finding(log(50_000)), ["text_output"])  # $1.00
        self.assertEqual(self.finding(log(49_999)), [])


class Prices(Case):
    def test_unknown_model(self):  # [5]
        log = Log().user().request("m1", model="claude-next-9", inp=1200, w5=3000, read=2_500_000, out=700)
        shown = self.text(log)
        self.assertIn(" · no price\n", shown)
        self.assertIn("note: claude-next-9 isn't in the price table, so the total leaves it out "
                      "(1k input, 3k cache write, 2.5M cache read, 700 output tokens)", shown)
        self.assertNotIn("$", shown)
        shown = self.text(log.request("m2", out=100_000))
        self.assertIn("$2.00", shown)
        self.assertIn("note: claude-next-9 isn't", shown)
        shown = self.json(log.request("m3", model="claude-next-9", inp=300))
        self.assertEqual(shown["unpriced"][0]["tokens"]["input"], 1500)

    def test_no_price_is_no_cost_of_zero(self):  # [5]
        log = Log().user().set_context("m1", "alpha").wait(hours=1)
        log.lines = [line.replace(OPUS, "claude-next-9") for line in log.lines]
        shown = self.json(log.request("m2", model="claude-next-9", w1=50_000))
        self.assertEqual({k for k, v in shown["cost"].items() if v is None}, {"total", "input", "cache_write"})
        self.assertEqual({v for v in shown["cost"].values() if v is not None}, {0})  # no tokens of that kind
        self.assertEqual([shown[k][0]["cost"] for k in ("projects", "models")], [None, None])
        self.assertEqual((shown["idle_rewrites"]["count"], shown["idle_rewrites"]["cost"], shown["partial"]), (1, None, False))
        shown = self.json(log.request("m3", out=50_000))
        self.assertEqual((shown["cost"]["total"], shown["partial"]), (1, True))
        self.assertEqual((shown["projects"][0]["cost"], shown["projects"][0]["partial"]), (1, True))
        self.assertEqual({m["model"]: (m["cost"], m["partial"]) for m in shown["models"]}, {OPUS: (1, False), "claude-next-9": (None, False)})
        shown = self.json(Log().user().request("m1", inp=1))
        self.assertEqual((shown["partial"], shown["projects"][0]["partial"]), (False, False))

    def test_subagents_without_a_price(self):  # [5]
        self.write(Log().user().request("m1", out=1000))
        self.write(Log().request("s1", model="claude-next-9", out=1000), agent="agent-a", kind="x")
        self.assertIn(" · subagents no price\n", self.text())
        self.write(Log().request("s2", out=1000), agent="agent-b", kind="x")
        self.assertIn(" · subagents 50%\n", self.text())

    def test_figures_without_a_price_in_a_mixed_session(self):  # [5]
        text = [{"type": "text", "text": "abc"}]
        new = {"model": "claude-next-9"}
        log = Log().user().request("m0", inp=1).user("<task-notification>").wait(hours=1)
        log.request("n1", w1=50_000, **new).request("n2", text, read=300_000, out=900, **new)
        shown = self.json(log)
        names = ("idle_rewrites", "short_wakes", "large_context", "text_output")
        self.assertEqual([(shown[k]["cost"], shown[k]["share"], shown[k]["partial"]) for k in names], [(None, None, False)] * 4)
        self.assertEqual({k for k, v in shown["cost"].items() if v is None}, {"cache_write", "cache_read", "output", "text"})
        self.assertEqual((shown["cost"]["total"], shown["partial"]), (0.000004, True))
        log.request("m3", text, read=300_000, out=900).wait(hours=1).request("m4", w1=50_000)
        shown = self.json(log)
        self.assertEqual([shown[k]["partial"] for k in names], [True] * 4)
        self.assertEqual([round(shown[k]["cost"], 6) for k in names], [0.4, 0.478, 0.02, 0.018])
        self.assertNotIn(None, shown["cost"].values())

    def test_each_kind(self):
        log = Log().user().request("m1", inp=1_000_000, w5=1_000_000, w1=1_000_000, read=1_000_000, out=1_000_000)
        cost = self.json(log)["cost"]
        self.assertEqual((cost["input"], cost["cache_write"], cost["cache_read"], cost["output"], cost["total"]), (4, 13, 0.2, 20, 37.2))

    def test_cache_writes_by_lifetime(self):
        for written, five, expected in ((10, 4, (4, 6)), (10, 30, (10, 0)), (10, None, (0, 10))):
            usage = {"cache_creation_input_tokens": written, "cache_creation": {"ephemeral_5m_input_tokens": five}}
            tokens = self.json(Log().user().request("m1", usage=usage))["tokens"]
            self.assertEqual((tokens["cache_write_5m"], tokens["cache_write_1h"]), expected)

    def test_fast_mode(self):  # [13]
        self.assertEqual(self.json(Log().user().request("m1", read=1_000_000, out=1_000_000, speed="fast"))["cost"]["total"], 40.4)
        shown = self.text(Log().user().request("m1", model="claude-sonnet-5-6", out=1_000_000, speed="fast"))
        self.assertIn("note: claude-sonnet-5-6 in fast mode isn't in the price table", shown)

    def test_size_limit(self):  # [13]
        def cost(**tokens):
            return self.json(Log().user().request("m1", model=HAIKU, **tokens))["cost"]["total"]
        self.assertAlmostEqual(cost(read=60_000, w5=40_000, out=1000), 0.0061)
        self.assertAlmostEqual(cost(read=60_001, w5=40_000, out=1000), 0.03050005)

    def test_a_changed_price(self):  # [13], the part without a record
        self.write(Log().user().request("m1", out=1_000_000))
        with unittest.mock.patch.dict(os.environ, CLAUDE_CONFIG_DIR=self.config):
            requests = cg_usage.read_session(SID).requests
        before = cg_usage.figures(requests)["cost"]["total"]
        with unittest.mock.patch.dict(cg_usage.PRICES, {OPUS: cg_usage._prices(4000, 200, 30000)}):
            self.assertEqual(cg_usage.figures(requests)["cost"]["total"] - before, 10 * cg_usage.DOLLAR)

    def test_table(self):  # P1: the price page, input / cache read / output of every model
        page = """fable-5-2 8 .2 40, mythos-5-2 8 .2 40, fable-5-1 10 .25 50, mythos-5-1 10 .25 50, fable-5 10 1 50, mythos-5 10 1 50,
            opus-5-6 4 .2 20, opus-5-5 4 .2 20, opus-5 5 .5 25, opus-4-8 5 .5 25, opus-4-7 5 .5 25, opus-4-6 5 .5 25, opus-4-5 5 .5 25,
            opus-4-5-20251101 5 .5 25, opus-4-1-20250805 15 1.5 75, opus-4-20250514 15 1.5 75, sonnet-5-6 2 .1 10, sonnet-5-5 2 .1 10,
            sonnet-5 2 .2 10, sonnet-4-6 3 .3 15, sonnet-4-5 3 .3 15, sonnet-4-5-20250929 3 .3 15, sonnet-4-20250514 3 .3 15,
            haiku-5-5 .1 .01 .5, haiku-4-5-20251001 1 .1 5"""
        rows = {"claude-" + name: tuple(round(1000 * float(v)) for v in values) for name, *values in map(str.split, page.split(","))}
        self.assertEqual({m: (p["standard"][0],) + p["standard"][3:] for m, p in cg_usage.PRICES.items()}, rows)
        self.assertEqual({m for m, p in cg_usage.PRICES.items() if p["fast"]},
                         {"claude-fable-5-2", "claude-mythos-5-2", "claude-opus-5-6", "claude-opus-5-5", "claude-opus-5"})
        for model, speed, row in (("claude-fable-5-1", "standard", (10000, 12500, 20000, 250, 50000)),
                                  ("claude-opus-5", "standard", (5000, 6250, 10000, 500, 25000)),
                                  ("claude-sonnet-5-6", "standard", (2000, 2500, 4000, 100, 10000)),
                                  (HAIKU, "standard", (100, 125, 200, 10, 500)),
                                  ("claude-fable-5-2", "fast", (16000, 20000, 32000, 400, 80000))):
            self.assertEqual(cg_usage.PRICES[model][speed], row)


class Unreadable(Case):  # [6]
    def test_broken_lines(self):
        bad = Log().user()
        bad.raw("{not json").raw("[1]").raw('"text"').raw("[" * 100_000)
        bad.request("b1", usage={"input_tokens": "5"}).request("b2", usage={"input_tokens": True}).request("b3", usage={"input_tokens": -1})
        bad.request("b4", usage={"input_tokens": 1.5}).request("b5", usage=[1]).request("b6", content="x", inp=1, timestamp="yesterday")
        bad.request("b7", content=[1], inp=1).request("b8", content=[{"type": "tool_use", "input": "x"}], inp=1)
        bad.request(7, inp=1).request("b9", model="a model\nwith text", inp=1).add(type="user", message="x")
        bad.request("c1", inp=1, timestamp="0001-01-01T00:00:00+14:00").request("c2", inp=1, timestamp="9999-12-31T23:59:59-14:00")
        bad.request("c3", inp=1, speed=[1]).request("c4", inp=1, isSidechain="no").user("x", isMeta="no").user("x", isCompactSummary=1).request("c5", inp=1, uuid=5)
        bad.request("m1", inp=3).request("m1", inp=9, model="words of the session")
        path = self.write(bad)
        with open(path, "ab") as f:
            f.write(b'{"type": "\xff"}\n')
        shown = self.json()
        self.assertEqual((shown["requests"], shown["tokens"]["input"]), (1, 3))
        self.assertEqual(shown["unread"], {"logs": 0, "lines": 24})
        self.assertIn("note: couldn't read 24 lines\n", self.text())

    def test_a_broken_line_leaves_no_trace(self):
        call = [{"type": "tool_use", "id": "t", "name": "Bash", "input": {"command": "cg session set-context --area a --project other"}}]
        log = Log().user().request(5, call, inp=1).user([{"type": "tool_result", "tool_use_id": "t", "content": ""}])
        log.request("m1", inp="1", uuid="same").request("m1", inp=1, uuid="same")
        self.assertEqual(self.projects(log), {"(none)": 1})
        log = Log().user().request("m1", call, inp=1)
        log.user([{"type": "tool_result", "tool_use_id": "t", "content": ""}, {"type": "tool_result", "tool_use_id": 5, "content": ""}])
        shown = self.json(log)
        self.assertEqual((shown["projects"][0]["project"], shown["unread"]["lines"]), ("(none)", 1))

    def test_links_and_unreadable_logs(self):
        self.write(Log().user().request("m1", inp=1))
        closed = self.write(Log().request("s1", inp=1), agent="agent-closed", kind="x")
        target = os.path.join(self.config, "elsewhere.jsonl")
        os.rename(self.write(Log().request("s2", inp=1), agent="agent-link", kind="x"), target)
        os.symlink(target, os.path.join(self.project, SID, "subagents", "agent-link.jsonl"))
        os.mkfifo(os.path.join(self.project, SID, "subagents", "agent-fifo.jsonl"))
        os.chmod(closed, 0)
        readable = os.access(closed, os.R_OK)  # as root, mostly
        shown = self.json()
        self.assertEqual(shown["requests"], 2 if readable else 1)
        self.assertEqual(shown["unread"], {"logs": 0 if readable else 1, "lines": 0})

    def test_a_linked_main_log_or_folder(self):
        log, moved = os.path.join(self.project, SID + ".jsonl"), os.path.join(self.config, "elsewhere", SID + ".jsonl")
        os.mkdir(os.path.dirname(moved))
        os.rename(self.write(Log().user().request("m1", inp=1)), moved)
        os.symlink(moved, log)
        self.assertIn("no session " + SID, self.run_usage(SID, code=1))
        os.unlink(log)
        os.symlink(os.path.dirname(moved), os.path.join(self.config, "projects", "-linked"))
        self.assertIn("no session " + SID, self.run_usage(SID, code=1))


class Private(Case):  # [7]
    def test_no_text(self):
        mark = "MARKER"
        log = Log().add(type="ai-title", aiTitle=mark).add(type="last-prompt", lastPrompt=mark).add(type="agent-setting", agentSetting="reviewer")
        log.user(mark + "\nitem: https://user@example.com/o/r/issues/7\n").add(type="attachment", attachment={"content": mark})
        log.bash("m1", "echo " + mark + "; cg session set-context --area tools --project " + mark, mark)
        log.request("m2", [{"type": "text", "text": mark}, {"type": "thinking", "thinking": mark}], out=100_000, speed=mark)
        log.request("m3", model=mark + " " + mark, inp=1).raw(mark).add(type="system", subtype="compact_boundary", content=mark)
        self.write(log)
        self.write(Log().user(mark).request("s1", [{"type": "text", "text": mark}], inp=1), agent="agent-a", kind="helper")
        for output in (self.text(), self.run_usage(SID, "--json")):
            self.assertIn("helper" if output.startswith("{") else "reviewer", output)
            self.assertNotIn(mark, output)
            self.assertNotIn("example.com", output)

    def test_item(self):  # R8
        def item(url, role="reviewer", before="", after=""):
            log = Log()
            if role:
                log.add(type="agent-setting", agentSetting=role)
            log.user(before + "item: " + url + after).user("item: https://example.com/a/b/issues/9")
            return self.json(log.request("m1", inp=1))["item"]
        good = "https://git.example.com:8443/o/r/pull/12"
        self.assertEqual(item(good, before="work\n", after="\nmore"), good)
        self.assertIsNone(item(good, role=None))
        self.assertIsNone(item(good, before="the "))
        for bad in ("http://example.com/o/r/issues/1", "https://u:p@example.com/o/r/issues/1", good + "?token=x", good + "#x",
                    good + "/files", "https://example.com/o/r/wiki/1", good + " now",
                    "https://example.com/o/" + "r" * 500 + "/issues/1"):
            with self.subTest(bad):
                self.assertIsNone(item(bad))


class Output(Case):
    def test_all_lines(self):
        log = Log().add(type="custom-title", customTitle="fix-login").add(type="agent-name", agentName="other")
        log.add(type="agent-setting", agentSetting="reviewer").user().set_context("m1", "web-shop")
        log.request("m2", [{"type": "text", "text": "x" * 25}, {"type": "tool_use", "name": "Bash", "input": {"a": "y" * 60}}],
                    w1=37_000, out=20_000, think=8_000)
        log.add(type="system", subtype="compact_boundary").wait(hours=2, minutes=10).request("m3", read=212_400)
        self.assertEqual(self.text(log).splitlines(), [
            "fix-login · reviewer · web-shop · 2h10m · $0.74",
            "cost: cache write 40%, cache read 6%, output 54% (thinking 22%, text 8%, tool calls 24%, estimated)",
            "context: first request 1, largest 212k, compactions 1",
        ])

    def test_default_session(self):
        self.write(Log().add(type="custom-title", customTitle="one").user().request("m1", inp=1))
        self.write(Log().add(type="custom-title", customTitle="two").user().request("m1", inp=1), sid="other")
        self.assertTrue(self.run_usage(CLAUDE_CODE_SESSION_ID=SID).startswith("one "))
        self.assertTrue(self.run_usage(CLAUDE_CODE_SESSION_ID=SID, CG_SESSION_ID="other").startswith("two "))
        self.assertTrue(self.run_usage(SID, CG_SESSION_ID="other").startswith("one "))

    def test_errors(self):  # S5
        self.assertIn("no current session", self.run_usage(code=1))
        self.assertIn("no session nope", self.run_usage("nope", code=1))
        self.assertIn("not a session id: ../x?", self.run_usage("../x\x1b", code=1))
        self.config = os.path.join(self.config, "missing")
        self.assertIn("can't read the folder", self.run_usage(SID, code=1))

    def test_no_requests_yet(self):
        self.assertEqual(self.text(Log().user()), "11111111 · (none) · no requests yet\n")
        shown = self.json()
        self.assertEqual((shown["requests"], shown["cost"]["total"], shown["idle_rewrites"]["cost"], shown["partial"]), (0, 0, 0, False))

    def test_characters_in_names(self):
        self.write(Log().add(type="custom-title", customTitle="a\x1b[31m\u202eb\ud800é").user().request("m1", inp=1))
        self.assertTrue(self.run_usage(SID, LC_ALL="C").startswith("a?[31m?b?é · "))

    def test_long_names(self):
        log = Log().add(type="custom-title", customTitle="n" * 5000).add(type="agent-setting", agentSetting="r" * 5000)
        self.write(log.user().request("m1", inp=1))
        self.write(Log().request("s1", inp=1), agent="agent-a", kind="k" * 5000)
        shown = self.json()
        self.assertEqual([len(shown["name"]), len(shown["role"]), len(shown["subagents"][0]["type"])], [200] * 3)
        log = Log().user().bash("m1", "cg session set-context --area " + ",".join(["a" * 60] * 50) + " --project p")
        self.assertEqual(len(self.json(log)["projects"][0]["area"]), 200)

    def test_closed_pipe(self):
        self.write(Log().user().request("m1", inp=1))
        reader, writer = os.pipe()
        os.close(reader)
        with os.fdopen(writer, "wb") as closed:
            done = subprocess.run([sys.executable, PROGRAM, "session", SID], env=dict(os.environ, CLAUDE_CONFIG_DIR=self.config),
                                  stdout=closed, stderr=subprocess.PIPE, encoding="utf-8")
        self.assertEqual((done.returncode, done.stderr), (141, ""))

    def test_a_clock_set_back(self):
        log = Log().user().request("m1", inp=1).wait(hours=-1).request("m1", inp=1)
        self.assertEqual(self.json(log)["seconds"], 0)
        self.assertIn(" · 0m · ", self.text())

    def test_characters_in_the_config_folder(self):
        moved = os.path.join(self.config, "a\x1b[31m\u202eb")
        self.write(Log().user().request("m1", inp=1))
        os.mkdir(moved)
        os.rename(os.path.join(self.config, "projects"), os.path.join(moved, "projects"))
        self.config = moved
        self.assertTrue(self.json()["config"].endswith("/a?[31m?b"))

    def test_newest_log_of_a_moved_session(self):
        os.utime(self.write(Log().add(type="custom-title", customTitle="old").user().request("m1", inp=1)), (1, 1))
        self.project = os.path.join(self.config, "projects", "-a")
        os.makedirs(self.project)
        self.assertTrue(self.text(Log().add(type="custom-title", customTitle="new").user().request("m1", inp=1)).startswith("new "))

    def test_nothing_is_written(self):  # S1
        self.write(Log().user().request("m1", inp=1))
        self.write(Log().request("s1", inp=1), agent="agent-a", kind="x")

        def files():
            found = {}
            for folder, _, names in os.walk(self.config):
                found[folder] = None
                for path in (os.path.join(folder, name) for name in names):
                    with open(path, "rb") as f:
                        found[path] = f.read(), os.stat(path).st_mtime_ns
            return found
        before = files()
        self.text()
        self.json()
        self.assertEqual(files(), before)


class Recorded(Case):
    """A workspace with a record. Its git folder is made by hand, as git writes it."""

    def setUp(self):
        super().setUp()
        self.home = os.path.join(self.config, "home")
        self.ws = os.path.join(self.home, "ws")
        self.state = os.path.join(self.home, "state")
        os.makedirs(os.path.join(self.ws, ".git"))
        self.settings({})

    def settings(self, value):
        with open(os.path.join(self.ws, ".cg.json"), "w", encoding="utf-8") as f:
            json.dump(value, f)

    def write(self, log, sid=SID, agent=None, kind=None, cwd=None):
        if not agent:
            log.lines = [line for line in log.lines if '"type": "mode"' not in line]
            log.lines.insert(0, json.dumps({"type": "mode"}))
            log.lines.insert(1, json.dumps({"type": "mode", "cwd": cwd or self.ws}))
        return super().write(log, sid, agent, kind)

    def usage(self, *args, code=0, cwd=None, **env):
        environment = {k: v for k, v in os.environ.items() if not k.startswith("CG_") and k != "CLAUDE_CODE_SESSION_ID"}
        environment.update(CLAUDE_CONFIG_DIR=self.config, XDG_STATE_HOME=self.state, TZ="UTC")
        environment.update(env)
        done = subprocess.run([sys.executable, PROGRAM, *args], env=environment, cwd=cwd or self.ws, capture_output=True, encoding="utf-8")
        self.assertEqual(done.returncode, code, done.stdout + done.stderr)
        self.assertNotIn("Traceback", done.stderr)
        return done.stdout if code == 0 else done.stderr

    def report(self, *args, since="2026-12-01", **env):
        return json.loads(self.usage("--since", since, "--json", *args, **env))

    def rows(self, by, *args, **env):
        return {row[by]: row for row in self.report("--by", by, *args, **env)["rows"]}

    def folder(self):
        (name,) = os.listdir(os.path.join(self.state, "cg-usage"))
        return os.path.join(self.state, "cg-usage", name)

    def files(self):
        folder, found = self.folder(), {}
        for name in os.listdir(folder):
            if name.endswith(".gz"):
                with open(os.path.join(folder, name), "rb") as f:
                    found[name[:-len(".jsonl.gz")]] = f.read()
        return found

    def lines(self, sid=SID):
        return [json.loads(line) for line in gzip.decompress(self.files()[sid]).splitlines()]

    def saved_state(self, change=None):
        (name,) = [n for n in os.listdir(self.folder()) if n.startswith("collected-")]
        path = os.path.join(self.folder(), name)
        with open(path, encoding="utf-8") as f:
            saved = json.load(f)
        if change:
            saved.update(change)
            with open(path, "w", encoding="utf-8") as f:
                json.dump(saved, f)
        return saved

    def linked_worktree(self, path):
        """A linked worktree of the workspace, as git writes it."""
        own = os.path.join(self.ws, ".git", "worktrees", os.path.basename(path))
        os.makedirs(own)
        os.makedirs(path)
        for file, text in ((os.path.join(path, ".git"), "gitdir: " + own), (os.path.join(own, "commondir"), "../.."),
                           (os.path.join(own, "gitdir"), os.path.join(path, ".git")), (os.path.join(path, ".cg.json"), "{}")):
            with open(file, "w", encoding="utf-8") as f:
                f.write(text + "\n")
        return path


class Collect(Recorded):
    def test_what_a_line_holds(self):  # K1
        log = Log().add(type="custom-title", customTitle="fix-login").add(type="agent-setting", agentSetting="reviewer")
        log.user("item: https://example.com/o/r/issues/7").set_context("m1", "alpha")
        log.request("m2", [{"type": "text", "text": "abc"}], w5=1, w1=2, read=3, inp=4, out=50, think=6, speed="fast")
        log.add(type="system", subtype="compact_boundary").wait(minutes=1).user("<task-notification>").request("m3", inp=1)
        log.request("m4", [{"type": "thinking", "thinking": ""}], usage={"output_tokens": 9})
        self.write(log)
        self.write(Log().request("s1", inp=8), agent="agent-a", kind="Explore")
        self.usage("collect")
        head, *lines = self.lines()
        self.assertEqual(head, {"schema": 1, "session": SID, "name": "fix-login", "role": "reviewer",
                                "item": "https://example.com/o/r/issues/7", "config": self.config})
        ids = [line.pop("id") for line in lines]
        self.assertTrue(all(re.fullmatch("[0-9a-f]{16}", i) for i in ids) and len(set(ids)) == 5, ids)
        start = datetime(2026, 12, 1, 10, tzinfo=timezone.utc).timestamp()
        for line in lines:
            line["time"] -= start
            self.assertEqual((line.pop("model"), line.pop("project"), line.pop("area")), (OPUS, "alpha", "tools"))
        call = len("Bash") + len(json.dumps({"command": "cg session set-context --area tools --project alpha"}))
        self.assertEqual(sorted(lines, key=lambda line: (line["time"], "agent" in line)), [
            {"time": 1, "input": 1, "tool_chars": call, "first": True, "turn": 0, "turn_requests": 2},
            {"time": 1, "agent": "Explore", "input": 8},
            {"time": 3, "speed": "fast", "input": 4, "cache_write_5m": 1, "cache_write_1h": 2, "cache_read": 3, "output": 50,
             "thinking": 6, "text_chars": 3, "gap": 2, "turn": 0, "turn_requests": 2},
            {"time": 64, "input": 1, "gap": 61, "after_compaction": True, "wake": True, "turn": 1, "turn_requests": 2},
            {"time": 65, "output": 9, "undivided": True, "gap": 1, "wake": True, "turn": 1, "turn_requests": 2}])

    def test_stored_figures_are_those_of_the_log(self):
        """Every figure of a session is the same from its log and from its record."""
        log = Log().user().set_context("m1", "alpha").request("m2", [{"type": "text", "text": "abc"}], read=300_000, out=900, speed="fast")
        log.wait(hours=1).user("<task-notification>").request("m3", [{"type": "thinking", "thinking": ""}], w1=90_000, usage=None, out=70)
        log.request("m4", [{"type": "thinking", "thinking": ""}, {"type": "text", "text": "a"}], usage={"output_tokens": 90})
        self.write(log.request("m5", model="claude-next-9", out=5))
        self.write(Log().request("s1", inp=8), agent="agent-a", kind="Explore")
        shown, row = json.loads(self.usage("session", SID, "--json")), self.report()
        for key in ("tokens", "idle_rewrites", "short_wakes", "large_context", "text_output", "partial", "unpriced", "requests"):
            self.assertEqual(shown[key], row[key], key)
        self.assertEqual(shown["cost"]["total"], row["cost"])
        self.assertEqual(shown["context"]["largest_request"], row["rows"][0]["context"]["median_largest_request"])

    def test_twice_gives_identical_files(self):  # [8]
        self.write(Log().user().set_context("m1", "alpha").request("m2", w1=9))
        self.write(Log().user().request("n1", inp=1), sid="other")
        self.usage("collect")
        before = self.files()
        self.assertEqual(set(before), {SID, "other"})
        self.assertIn(" 0 new or changed", self.usage("collect"))
        self.assertEqual(self.files(), before)
        self.saved_state({"sessions": {}})  # and when everything is read again
        self.assertIn(" 2 new or changed", self.usage("collect"))
        self.assertEqual(self.files(), before)

    def test_deleted_logs(self):  # [8]
        self.write(Log().user().set_context("m1", "alpha").request("m2", out=90_000))
        self.write(Log().request("s1", inp=8), agent="agent-a", kind="Explore")
        def table():
            return self.usage("--since", "2026-12-01").split("collected from")[0]
        before = table()
        self.assertIn("alpha", before)
        shutil.rmtree(os.path.join(self.config, "projects"))
        os.mkdir(os.path.join(self.config, "projects"))
        self.assertEqual(table(), before)

    def test_a_deleted_subagent_log(self):  # [8]
        log = Log().user().set_context("m1", "alpha")
        self.write(log)
        gone = self.write(Log().request("s1", inp=8), agent="agent-a", kind="Explore")
        self.usage("collect")
        os.unlink(gone)
        self.write(log.request("m2", inp=1))
        self.usage("collect")
        self.assertEqual(sorted((r.get("agent"), r["project"]) for r in self.lines()[1:] if r.get("agent")), [("Explore", "alpha")])
        self.assertEqual(len(self.lines()), 4)

    def test_two_main_logs(self):  # K4
        """A session with logs in two folders: the newer one can go on, or start with a copy of the older one."""
        old = Log().add(type="custom-title", customTitle="old").user().set_context("m1", "alpha").add(type="system", subtype="compact_boundary")
        os.utime(self.write(old.request("m2", inp=1)), (1000, 1000))
        first, self.project = self.project, os.path.join(self.config, "projects", "-a")
        os.makedirs(self.project)
        for copied in (False, True):
            new = Log()
            new.lines, new.now = list(old.lines) if copied else [], old.now
            new.add(type="custom-title", customTitle="new").wait(hours=1).user().request("m3", w1=50_000)
            self.write(new)
            shutil.rmtree(self.state, ignore_errors=True)
            shown, session = self.report("--by", "session"), json.loads(self.usage("session", SID, "--json"))
            row = shown["rows"][0]
            self.assertEqual((shown["requests"], row["name"], row["context"]["compactions"], shown["idle_rewrites"]["count"]), (3, "new", 1, 1))
            self.assertEqual((session["requests"], session["name"], session["context"]["compactions"], session["projects"][0]["project"]), (3, "new", 1, "alpha"))
        os.chmod(os.path.join(first, SID + ".jsonl"), 0)
        if not os.access(os.path.join(first, SID + ".jsonl"), os.R_OK):  # not as root
            self.assertEqual(self.report()["collected"][0]["unread"]["logs"], 1)

    def two_logs(self, old=None):
        """The older log's path, and the newer one with a request an hour later."""
        old = old or Log().add(type="custom-title", customTitle="old").user().set_context("m1", "alpha").request("m2", inp=1)
        path = self.write(old)
        os.utime(path, (1000, 1000))
        self.project = os.path.join(self.config, "projects", "-a")
        os.makedirs(self.project)
        new = Log()
        new.now = old.now
        return path, new.wait(hours=1).user().request("m3", w1=50_000)

    def second_folder(self):
        self.project = os.path.join(self.config, "projects", "-a")
        os.makedirs(self.project)

    def test_back_to_an_earlier_log(self):  # K1
        """The logs are read in the order of their lines' times, so a request's pause is the one before it, whichever log that is in."""
        first = self.project
        a = Log().user().set_context("a1", "alpha").request("a2", inp=1)
        path = self.write(a)
        self.second_folder()
        b = Log()
        b.now = a.now
        for k in range(30):
            b.wait(minutes=4).request("b%d" % k, inp=1)
        other = self.write(b)
        for recorded_before in (False, True):
            shutil.rmtree(self.state, ignore_errors=True)
            self.write(b)
            with open(path, "w", encoding="utf-8") as f:
                f.write("\n".join(a.lines) + "\n")
            if recorded_before:
                self.usage("collect")
            back = Log()
            back.lines, back.now = list(a.lines), b.now
            back.user().request("a3", w1=50_000)
            self.project = first
            self.write(back)
            self.project = os.path.dirname(other)
            for gone in (False, True):
                if gone:
                    os.unlink(other)
                self.usage("collect")
                lines = self.lines()[1:]
                self.assertEqual((len(lines), [k for k, line in enumerate(lines) if line.get("first")]), (33, [0]))
                self.assertEqual((lines[-1]["gap"], lines[-1]["project"], lines[-1]["turn"]), (1, "alpha", 1))
                self.assertTrue(all(0 < line["gap"] < 300 for line in lines[1:]))
                self.assertEqual(self.report()["idle_rewrites"]["count"], 0)
                if not gone:
                    self.assertEqual(json.loads(self.usage("session", SID, "--json"))["idle_rewrites"]["count"], 0)

    def test_the_other_log_goes_before_the_return_is_recorded(self):  # K1, K4
        a = Log().user().request("a1", inp=1)
        path, first = self.write(a), self.project
        self.second_folder()
        b = Log()
        b.now = a.now
        other = self.write(b.wait(hours=2).request("b1", inp=1))
        self.usage("collect")
        os.unlink(other)
        a.now = b.now
        self.project = first
        self.assertEqual(self.write(a.request("a2", w1=50_000)), path)
        self.usage("collect")
        self.assertEqual([line.get("gap") for line in self.lines()[1:]], [None, 7201, 1])

    def test_an_older_log_that_was_written_last(self):  # K1
        """Copied or restored without its times, for example."""
        path, new = self.two_logs()
        os.utime(self.write(new), (1000, 1000))
        os.utime(path)
        self.usage("collect")
        head, *lines = self.lines()
        self.assertEqual((head["name"], [line.get("first", False) for line in lines]), ("old", [True, False, False]))
        self.assertTrue(all(line["gap"] > 0 for line in lines[1:]))

    def test_a_lost_log_that_held_no_whole_request(self):  # K4
        """It is noticed by its size in the state, also in later runs: nothing of what was recorded gets less."""
        thinking = Log().user().request("m0", inp=1).request("m1", [{"type": "thinking"}], usage={"input_tokens": 1, "output_tokens": 9})
        rest = Log()
        rest.now = thinking.now
        rest.request("m1", [{"type": "text", "text": "b" * 50}], usage={"input_tokens": 1, "output_tokens": 90}).request("m2", inp=1)
        first = Log().user().request("m1", [{"type": "text", "text": "a" * 100}], out=1)
        last = Log()
        last.now = first.now
        last.request("m1", [{"type": "text", "text": "b" * 50}], out=500)
        question = Log().user().request("m1", inp=1)
        compacted = Log()
        compacted.now = question.now
        compacted.add(type="custom-title", customTitle="kept").add(type="system", subtype="compact_boundary")
        question.wait(hours=2).request("m2", w1=50_000)
        for old, new, gone in ((first, last, 1), (question, compacted, 1), (thinking, rest, 0)):
            shutil.rmtree(self.state, ignore_errors=True)
            shutil.rmtree(os.path.join(self.config, "projects"))
            self.project = os.path.join(self.config, "projects", "-ws")
            os.makedirs(self.project)
            path = self.write(old)
            os.utime(path, (1000, 1000))
            self.second_folder()
            other = self.write(new)
            self.usage("collect")
            before = self.lines()
            left, log = ((path, old), (other, new))[1 - gone]
            os.unlink((path, other)[gone])
            self.usage("collect")
            self.assertEqual(self.lines(), before)
            self.project = os.path.dirname(left)
            self.write(log.wait(hours=1).request("m9", inp=1))
            self.usage("collect")
            head, *lines = self.lines()
            self.assertEqual((head, lines[-1]["id"]), (before[0], cg_usage.short_hash("m9")))
            self.assertEqual([dict(line, turn_requests=0) for line in lines[:-1]], [dict(line, turn_requests=0) for line in before[1:]])

    def test_a_lost_log_without_a_record_file(self):
        """The run goes on, and other sessions are recorded."""
        self.write(Log().user().request("n1", inp=1), sid="other")
        path, new = self.two_logs()
        self.write(new)
        real = cg_usage.open_log

        def fake(name):
            if name == path:
                raise PermissionError(13, "Permission denied")
            return real(name)
        with unittest.mock.patch.dict(os.environ, CG_EXTENSION_WORKSPACE=self.ws, XDG_STATE_HOME=self.state, CLAUDE_CONFIG_DIR=self.config), \
                unittest.mock.patch.object(cg_usage, "open_log", fake):
            cg_usage.collect(cg_usage.Workspace())
        self.assertEqual((len(self.lines()), len(self.lines("other"))), (2, 2))
        self.usage("collect")
        self.assertEqual(len(self.lines()), 4)
        os.unlink(path)
        os.unlink(os.path.join(self.folder(), SID + ".jsonl.gz"))  # as the README describes
        self.usage("collect")
        self.assertEqual(len(self.lines()), 2)

    def test_a_log_without_requests_that_got_shorter(self):
        self.write(Log().user("a long message " * 9))
        self.usage("collect")
        self.write(Log().user("x"))
        self.usage("collect")
        self.write(Log().user("x").request("m1", inp=1))
        self.usage("collect")
        self.assertEqual(len(self.lines()), 2)

    def test_a_recorded_request_keeps_its_turn(self):  # K4
        """The lost log held the message between two turns, so the log that is left shows them as one."""
        a = Log().user().request("a1", w1=100_000)
        b = Log()
        b.now = a.now
        b.user("<task-notification>x").request("b1", inp=1)
        a.now = b.now
        path = self.write(a.request("a2", inp=1))
        self.second_folder()
        other = self.write(b)
        self.usage("collect")
        before, wakes = self.lines(), self.report()["short_wakes"]
        self.assertEqual([(line["turn"], line.get("wake", False)) for line in before[1:]], [(0, False), (1, True), (1, True)])
        os.unlink(other)
        for _ in range(2):
            self.usage("collect")
            self.assertEqual((self.lines(), self.report()["short_wakes"]), (before, wakes))
        self.project = os.path.dirname(path)
        self.write(a.request("a3", inp=1))
        self.usage("collect")
        self.assertEqual(self.lines()[1:-1], before[1:])
        self.assertEqual([self.lines()[-1][key] for key in ("turn", "turn_requests", "wake")], [1, 3, True])

    def test_a_wake_that_grows_after_a_loss(self):  # K4, U2
        """Its first line keeps the length it was recorded with, but the wake doesn't count as a short one."""
        path, new = self.two_logs()
        other = self.write(new.user("<task-notification>x").request("w0", inp=1))
        self.usage("collect")
        os.unlink(path)
        for k in range(1, 12):
            new.request("w%d" % k, inp=1)
        self.usage("collect")
        self.assertEqual(self.report()["short_wakes"]["count"], 1)
        self.write(new)
        self.usage("collect")
        self.assertEqual({line["turn_requests"] for line in self.lines()[1:] if line.get("wake")}, {1, 12})
        self.assertEqual(self.report()["short_wakes"]["count"], 0)
        self.assertTrue(os.path.exists(other))

    def test_a_wake_that_grows_on_the_next_day(self):  # K4, U2
        """The days before are reported with the length that the wake had in the end."""
        path, new = self.two_logs()
        self.write(new.user("<task-notification>x").request("w0", inp=1))
        self.usage("collect")
        day = datetime.fromtimestamp(self.lines()[-1]["time"]).date().isoformat()
        os.unlink(path)
        new.wait(hours=30)
        for k in range(1, 12):
            new.request("w%d" % k, inp=1)
        self.write(new)
        self.usage("collect")
        shown = self.report("--until", day)
        self.assertEqual((shown["requests"], shown["short_wakes"]["count"]), (4, 0))

    def test_the_project_after_the_log_that_set_it_went(self):  # K4
        """A new request takes the project of the request recorded after its log's last set-context; a later one counts again."""
        a = Log().user().set_context("a1", "alpha")
        self.write(a)
        first = self.project
        self.second_folder()
        b = Log()
        b.now = a.now
        other = self.write(b.wait(minutes=5).user().set_context("b1", "beta").request("b2", inp=1))
        self.usage("collect")
        before = self.lines()[1:]
        os.unlink(other)
        self.project = first
        a.now = b.now
        self.write(a.user().request("a2", inp=1))
        for _ in range(2):
            self.usage("collect")
            self.assertEqual((self.lines()[1:-1], self.lines()[-1]["project"]), (before, "beta"))
        self.write(a.request("a3", inp=1).set_context("a4", "gamma").request("a5", inp=1))
        self.usage("collect")
        self.assertEqual([line["project"] for line in self.lines()[-4:]], ["beta", "beta", "beta", "gamma"])

    def test_a_recorded_request_without_a_project_is_passed_over(self):  # K4
        def line(key, when, project=None):
            return dict({"id": key, "time": when, "agent": "x"}, **({"project": project, "area": project} if project else {}))
        recorded = {r["id"]: r for r in (line("r1", 20, "beta"), line("r2", 30), line("r3", 60))}
        for calls, when, expected in (([10], 40, "beta"), ([20], 40, "alpha"), ([25], 40, "alpha"), ([50], 70, "alpha"), ([], 65, "beta"), ([80], 65, "beta")):
            changed = cg_usage.Changed.__new__(cg_usage.Changed)
            changed.calls = calls
            self.assertEqual([r["project"] for r in changed._added(recorded, [line("new", when, "alpha")])], [expected])

    def test_the_name_stays_after_a_loss(self):  # K4
        path, new = self.two_logs()
        other = self.write(new.add(type="custom-title", customTitle="new"))
        self.usage("collect")
        head = self.lines()[0]
        os.unlink(other)
        self.usage("collect")
        self.assertEqual((head["name"], self.lines()[0]), ("new", head))

    def test_recorded_lines_stay_byte_for_byte(self):  # K4
        """Record, lose a log, add requests, run twice."""
        def stored():
            return gzip.decompress(self.files()[SID]).splitlines()
        for gone in (0, 1):
            shutil.rmtree(self.state, ignore_errors=True)
            shutil.rmtree(os.path.join(self.config, "projects"))
            self.project = os.path.join(self.config, "projects", "-ws")
            os.makedirs(self.project)
            old = Log().user().set_context("m1", "alpha").request("m2", inp=1)
            path, new = self.two_logs(old)
            other = self.write(new)
            self.usage("collect")
            before = stored()
            os.unlink((path, other)[gone])
            left, log = ((other, new), (path, old))[gone]
            self.project = os.path.dirname(left)
            for k in range(3):
                self.usage("collect")
                self.assertEqual(stored()[:len(before)], before)
                files = self.files()
                self.usage("collect")
                self.assertEqual(self.files(), files)
                before = stored()
                log.now = max(log.now, new.now)
                self.write(log.user("<task-notification>x").request("x%d" % k, inp=1).request("y%d" % k, inp=1))
            self.assertEqual(len(before), 1 + 3 + 4)

    def test_a_folder_line_without_a_time(self):  # K5
        """It has the time of the lines around it, so a later log's folder isn't taken for the one the session started in."""
        first, second = os.path.join(self.home, "1"), os.path.join(self.home, "2")
        for path, day, folder in ((first, "01", "/early"), (second, "02", "/late")):
            line = {"cwd": folder, "timestamp": "2026-12-01T10:00:00Z"} if folder == "/early" else {"cwd": folder}
            with open(path, "w", encoding="utf-8") as f:
                f.write(json.dumps(line) + "\n" + json.dumps({"timestamp": "2026-12-%sT10:00:00Z" % day}) + "\n")
        self.assertEqual(cg_usage.start_folder([second, first]), "/early")

    def test_a_replaced_log_stays_replaced(self):  # K4
        """Also when it has got longer than it was, and when its folder couldn't be read for one run."""
        text = [{"type": "text", "text": "a" * 300}]
        log = Log().user().request("m1", text, out=100).request("m1", text, out=500)
        self.write(log)
        self.usage("collect")
        del log.lines[-1]
        for k in range(4):
            self.write(log)
            self.usage("collect")
            self.assertEqual([self.lines()[1][key] for key in ("output", "text_chars")], [500, 600])
            log.request("n%d" % k, text, inp=1)
            if k == 2:
                os.rename(self.project, self.project + ".away")
                self.usage("collect")
                os.rename(self.project + ".away", self.project)

    def test_a_log_that_fails_halfway(self):
        path, new = self.two_logs()
        real = cg_usage.open_log

        class Failing(io.BytesIO):
            def __next__(self):
                line = super().__next__()
                if b'"m2"' in line:
                    raise OSError(5, "Input/output error")
                return line

        def fake(name):
            if name != path:
                return real(name)
            with open(name, "rb") as f:
                return Failing(f.read())
        with unittest.mock.patch.object(cg_usage, "open_log", fake):
            session = cg_usage.load_session(SID, "/c", [path], [])
            self.assertEqual((session.main_read, session.unread_logs, session.unread_mains), (False, 1, 1))
            session = cg_usage.load_session(SID, "/c", [path, self.write(new)], [])
            self.assertEqual((session.main_read, session.unread_logs, session.unread_mains), (True, 1, 1))

    def test_a_copy_of_a_file_holds_no_requests(self):  # K6
        self.write(Log().user().request("m1", inp=1).request("m2", inp=1))
        self.usage("collect")
        path = os.path.join(self.folder(), SID + ".jsonl.gz")
        os.rename(path, os.path.join(self.folder(), "old-" + SID + ".jsonl.gz"))
        shown = self.report()
        self.assertEqual((shown["requests"], shown["unread_record_files"]), (2, ["old-" + SID + ".jsonl.gz"]))

    def test_the_counts_of_a_split_request_stay(self):  # K4
        for gone in (0, 1):
            shutil.rmtree(self.state, ignore_errors=True)
            shutil.rmtree(os.path.join(self.config, "projects"))
            self.project = os.path.join(self.config, "projects", "-ws")
            os.makedirs(self.project)
            old = Log().user().request("m1", inp=1).request("m2", [{"type": "text", "text": "a" * 100}], out=1)
            path, new = self.two_logs(old)
            new.lines, new.now = [], old.now
            new.request("m2", [{"type": "text", "text": "b" * 50}], out=500).request("m3", inp=1)
            other = self.write(new)
            self.usage("collect")
            before = self.lines()
            os.unlink((path, other)[gone])
            self.usage("collect")
            self.assertEqual(self.lines(), before)
            self.assertEqual((before[2]["output"], before[2]["text_chars"]), (500, 150))

    def test_one_of_two_main_logs_goes(self):  # K4
        """What the older log said about the requests stays, for those that were recorded and for later ones."""
        path, new = self.two_logs()
        self.write(new)
        self.usage("collect")
        before = self.lines()
        os.unlink(path)
        self.usage("collect")
        self.assertEqual(self.lines(), before)
        new.request("m4", inp=1).user().request("m5", inp=1)
        self.write(new)
        self.usage("collect")
        head, *lines = self.lines()
        self.assertEqual((head["name"], [line["project"] for line in lines], sum(line.get("first", False) for line in lines)), ("old", ["alpha"] * 5, 1))
        self.assertEqual([line["turn"] for line in lines], [0, 0, 1, 1, 4])
        self.assertEqual(self.report()["idle_rewrites"]["count"], 1)

    def test_a_turn_across_two_logs_when_one_goes(self):  # K4
        """A long wake doesn't become a short one, and requests that come later in it belong to it."""
        old, new = Log().user("<task-notification>x"), Log()
        for k in range(4):
            old.request("a%d" % k, inp=1)
        path, _ = self.two_logs(old)
        new.now = old.now
        for k in range(4):
            new.request("b%d" % k, inp=1)
        self.write(new)
        self.usage("collect")
        os.unlink(path)
        self.write(new.request("b4", inp=1))
        for _ in range(2):
            self.usage("collect")
            self.assertEqual([(line["turn"], line["turn_requests"], line.get("wake")) for line in self.lines()[1:]], [(0, 8, True)] * 8 + [(0, 9, True)])
        self.assertEqual(self.report()["short_wakes"]["count"], 0)

    def test_a_wake_whose_message_went_with_the_older_log(self):  # K4
        for old, expected in ((Log().user("<task-notification>x"), [True]), (Log().user().request("m1", inp=1).user("<task-notification>x"), [False, True])):
            shutil.rmtree(self.state, ignore_errors=True)
            shutil.rmtree(os.path.join(self.config, "projects"))
            self.project = os.path.join(self.config, "projects", "-ws")
            os.makedirs(self.project)
            self.wake_in_the_older_log(old, expected)

    def wake_in_the_older_log(self, old, expected):
        path, new = self.two_logs(old)
        new.lines = [line for line in new.lines if json.loads(line)["type"] != "user"]  # it starts with the answer
        self.write(new)
        self.usage("collect")
        before = self.lines()
        os.unlink(path)
        self.usage("collect")
        self.assertEqual(self.lines()[1:], before[1:])
        self.assertEqual([line.get("wake", False) for line in before[1:]], expected)
        self.assertEqual(self.report()["short_wakes"]["count"], 1)
        if len(expected) == 1:
            return
        # A line that was edited by hand and lacks an optional number.
        head, first, last = self.lines()
        del first["turn_requests"]
        with open(os.path.join(self.folder(), SID + ".jsonl.gz"), "wb") as f:
            f.write(gzip.compress("".join(json.dumps(line) + "\n" for line in (head, first, last)).encode()))
        self.write(new.request("m4", inp=1))
        self.usage("collect")
        self.assertEqual([line.get("turn_requests") for line in self.lines()[1:]], [None, 1, 2])

    def test_a_set_context_after_one_of_two_logs_went(self):  # K4, R7
        """It counts for recorded requests that had no project; one recorded before it counts for new requests up to it."""
        for old, expected in ((Log().user().request("m1", inp=1), ["beta"] * 4), (None, ["alpha", "alpha", "alpha", "beta"])):
            shutil.rmtree(self.state, ignore_errors=True)
            shutil.rmtree(os.path.join(self.config, "projects"))
            self.project = os.path.join(self.config, "projects", "-ws")
            os.makedirs(self.project)
            path, new = self.two_logs(old)
            self.write(new)
            self.usage("collect")
            os.unlink(path)
            self.write(new.request("m4", inp=1).set_context("m5", "beta").request("m6", inp=1))
            for _ in range(2):
                self.usage("collect")
                shown = {line["id"]: line.get("project") for line in self.lines()[1:]}
            self.assertEqual([shown[cg_usage.short_hash(k)] for k in ("m3", "m4", "m5", "m6")], expected)

    def test_a_main_log_that_was_replaced(self):  # K4
        path, new = self.two_logs()
        self.usage("collect")
        os.unlink(path)
        self.write(new)
        self.usage("collect")
        lines = self.lines()[1:]
        self.assertEqual([(line["project"], line["turn"], line.get("first", False)) for line in lines], [("alpha", 0, True), ("alpha", 0, False), ("alpha", 2, False)])
        self.assertGreater(lines[2]["gap"], 3599)

    def test_a_request_split_across_two_main_logs(self):  # R2
        path, new = self.two_logs()
        new.request("m2", inp=1, out=500)
        self.write(new)
        shown = json.loads(self.usage("session", SID, "--json"))
        self.assertEqual((shown["requests"], shown["tokens"]["output"]), (3, 500))

    def test_collect_names_a_file_that_it_did_not_need(self):
        self.write(Log().user().request("m1", inp=1))
        self.usage("collect")
        with open(os.path.join(self.folder(), SID + ".jsonl.gz"), "wb") as f:
            f.write(b"damaged")
        output = self.usage("collect")
        self.assertIn("0 new or changed", output)
        self.assertIn(SID + ".jsonl.gz", output)

    def test_a_folder_that_was_open_to_others(self):  # K3
        self.write(Log().user().request("m1", inp=1))
        self.usage("collect")
        folders = (os.path.dirname(self.folder()), self.folder())
        for folder in folders:
            os.chmod(folder, 0o755)
        self.usage("collect")
        self.assertEqual([stat.S_IMODE(os.stat(f).st_mode) for f in folders], [0o700] * 2)
        os.rename(folders[1], folders[1] + ".away")
        os.symlink(folders[1] + ".away", folders[1])
        for args in (("collect",), ()):
            self.assertIn("won't use the record: ", self.usage(*args, code=1))  # and shows nothing from there
        with unittest.mock.patch.dict(os.environ, CG_EXTENSION_WORKSPACE=self.ws, XDG_STATE_HOME=self.state, CLAUDE_CONFIG_DIR=self.config):
            args = unittest.mock.Mock(since=None, until=None)
            os.chmod(folders[0], 0o777)
            for name, change, message in (("geteuid", {"return_value": os.getuid() + 1}, "another user"),
                                          ("fchmod", {"side_effect": PermissionError(1, "refused")}, "can't be checked and closed"),
                                          ("open", {"side_effect": PermissionError(13, "Permission denied")}, "can't be checked and closed")):
                with unittest.mock.patch.object(os, name, **change), self.assertRaisesRegex(cg_usage.Failure, message):
                    cg_usage.report_command(args)
            # Where nothing can be changed, a folder that others can only read keeps no one from the report.
            os.unlink(folders[1])
            os.rename(folders[1] + ".away", folders[1])
            for folder in folders:
                os.chmod(folder, 0o755)
            with unittest.mock.patch.object(os, "fchmod", side_effect=PermissionError(1, "refused")), \
                    contextlib.redirect_stdout(io.StringIO()) as output:
                cg_usage.report_command(cg_usage.report_parser().parse_args([]))
            self.assertIn("this is what the record held before", output.getvalue())
            os.rename(folders[1], folders[1] + ".away")
            os.symlink(folders[1] + ".away", folders[1])
            closed = []  # the upper folder is closed before the one below it is looked at
            with unittest.mock.patch.object(os, "fchmod", lambda fd, mode: closed.append(os.path.samestat(os.fstat(fd), os.stat(folders[0])))), \
                    self.assertRaisesRegex(cg_usage.Failure, "is a link"):
                cg_usage.report_command(args)
            self.assertEqual(closed[:1], [True])

    def test_nothing_is_written_behind_a_refused_folder(self):  # K3
        self.write(Log().user().request("m1", inp=1))
        self.usage("collect")
        upper, away = os.path.dirname(self.folder()), os.path.join(self.home, "away")
        shutil.rmtree(upper)
        os.mkdir(away)
        os.symlink(away, upper)
        for args in (("collect",), ("collect", "--due"), ()):
            self.assertIn("won't use the record: ", self.usage(*args, code=1))
        self.assertEqual(os.listdir(away), [])
        os.unlink(upper)
        os.chmod(self.state, 0o777)
        self.assertIn("since every user can write to " + os.path.realpath(self.state), self.usage("collect", code=1))
        self.assertEqual(os.listdir(self.state), [])
        os.chmod(self.state, 0o1777)
        self.usage("collect")

    def test_the_folders_above_the_record(self):  # K3
        above = os.path.join(os.path.realpath(self.home), "above")
        place = os.path.join(above, "state")
        os.makedirs(place)
        for mode, accepted in ((0o777, False), (0o1777, True), (0o775, True), (0o755, True)):
            os.chmod(above, mode)
            if accepted:
                self.assertTrue(cg_usage.check_place(place))
            else:
                self.assertRaisesRegex(cg_usage.Failure, "another user can replace", cg_usage.check_place, place)
        self.assertFalse(cg_usage.check_place(os.path.join(place, "missing")))
        real = os.lstat

        def owned_by(uid):
            def fake(path, *args, **more):
                info = real(path, *args, **more)
                return os.stat_result(info[:4] + (uid,) + info[5:]) if path == above else info
            return fake
        for uid, accepted in ((os.getuid() + 1, False), (0, True)):
            with unittest.mock.patch.object(os, "lstat", owned_by(uid)):
                if accepted:
                    self.assertTrue(cg_usage.check_place(place))
                else:
                    self.assertRaisesRegex(cg_usage.Failure, "since {} belongs to user id {}, not to you".format(re.escape(above), uid),
                                           cg_usage.check_place, place)
        root = os.stat_result((0o40755,) + os.stat("/")[1:4] + (os.getuid() + 1,) + os.stat("/")[5:])
        with unittest.mock.patch.object(os, "lstat", owned_by(os.getuid() + 1)), unittest.mock.patch.object(os, "stat", lambda path: root):
            self.assertTrue(cg_usage.check_place(place))  # a sandbox that maps only this user

    def test_a_link_on_the_way_to_the_record(self):  # K3
        """The place is resolved once, so what was checked is what is used; and nothing is created before the check."""
        self.write(Log().user().request("m1", inp=1))
        real, link, open_place = (os.path.join(self.home, name) for name in ("real", "link", "open"))
        os.mkdir(real)
        os.symlink(real, link)
        with unittest.mock.patch.dict(os.environ, CG_EXTENSION_WORKSPACE=self.ws, XDG_STATE_HOME=link):
            workspace = cg_usage.Workspace()
        self.assertTrue(workspace.record.startswith(os.path.realpath(real) + "/cg-usage/"))
        # Somebody else creates the missing folder between the check and its creation.
        with unittest.mock.patch.dict(os.environ, CG_EXTENSION_WORKSPACE=self.ws, XDG_STATE_HOME=os.path.join(self.home, "missing")):
            workspace = cg_usage.Workspace()
        os.mkdir(open_place)
        os.chmod(open_place, 0o777)
        create = os.mkdir

        def slower(path, mode):
            create(path)
            os.chmod(path, 0o777)
            raise FileExistsError
        with unittest.mock.patch.object(os, "mkdir", slower), self.assertRaisesRegex(cg_usage.Failure, "every user can write to"):
            cg_usage.check_folders(workspace, "write")
        self.assertEqual(os.listdir(os.path.join(self.home, "missing")), [])
        # As a link, with another folder still to be created below it.
        with unittest.mock.patch.dict(os.environ, CG_EXTENSION_WORKSPACE=self.ws, XDG_STATE_HOME=os.path.join(self.home, "gone", "below")):
            workspace = cg_usage.Workspace()

        def linked(path, mode):
            os.symlink(real, path)
            raise FileExistsError
        with unittest.mock.patch.object(os, "mkdir", linked), self.assertRaisesRegex(cg_usage.Failure, "is a link or no folder"):
            cg_usage.check_folders(workspace, "write")
        self.assertEqual(os.listdir(real), [])
        self.state = os.path.join(open_place, "a", "b")
        self.assertIn("every user can write to", self.usage("collect", code=1))
        self.assertEqual(os.listdir(open_place), [])

    def test_another_users_lock(self):
        self.write(Log().user().request("m1", inp=1))
        self.usage("collect")
        real, lock = os.fstat, os.stat(os.path.join(self.folder(), "lock"))

        def fake(fd):
            info = real(fd)
            return os.stat_result(info[:4] + (info.st_uid + 1,) + info[5:]) if os.path.samestat(info, lock) else info
        with unittest.mock.patch.dict(os.environ, CG_EXTENSION_WORKSPACE=self.ws, XDG_STATE_HOME=self.state, CLAUDE_CONFIG_DIR=self.config), \
                unittest.mock.patch.object(os, "fstat", fake), self.assertRaisesRegex(cg_usage.Failure, "`lock` belongs to another user"):
            cg_usage.collect(cg_usage.Workspace())

    def test_due_looks_at_the_folders_first(self):  # K7
        self.write(Log().user().request("m1", inp=1))
        self.usage("collect")
        folder = self.folder()
        os.chmod(folder, 0o755)
        self.usage("collect", "--due")
        self.assertEqual(stat.S_IMODE(os.stat(folder).st_mode), 0o755)  # nothing is due, so nothing changes
        os.chmod(folder, 0o777)  # others could have written that nothing is due
        self.usage("collect", "--due")
        self.assertEqual(stat.S_IMODE(os.stat(folder).st_mode), 0o700)
        os.rename(folder, folder + ".away")
        os.symlink(folder + ".away", folder)
        self.assertIn("is a link", self.usage("collect", "--due", code=1))

    def test_files_that_are_not_the_programs(self):  # K3, U6
        self.write(Log().add(type="custom-title", customTitle="one").user().request("m1", inp=1))
        self.usage("collect")
        path = os.path.join(self.folder(), SID + ".jsonl.gz")
        for session in ("other", "\x1b[31m", "../x"):
            head, line = self.lines()
            head["session"] = session
            with open(os.path.join(self.folder(), "copy.jsonl.gz"), "wb") as f:
                f.write(gzip.compress((json.dumps(head) + "\n" + json.dumps(line) + "\n").encode()))
            shown = self.report()
            self.assertEqual((shown["requests"], shown["unread_record_files"]), (1, ["copy.jsonl.gz"]))
        cg_usage.read_record(path)
        with unittest.mock.patch.object(os, "geteuid", lambda: os.getuid() + 1), self.assertRaises(cg_usage.Unreadable):
            cg_usage.read_record(path)

    def test_a_recorded_request_stays_without_the_main_log(self):  # K4
        path = self.write(Log().user().set_context("m1", "alpha"))
        self.write(Log().request("s1", inp=8), agent="agent-a", kind="Explore")
        self.usage("collect")
        before = self.lines()
        os.unlink(path)
        self.write(Log().request("s1", inp=9), agent="agent-a", kind="Explore")
        self.usage("collect")
        self.assertEqual(self.lines(), before)

    def test_a_deleted_main_log(self):  # [8]
        path = self.write(Log().add(type="custom-title", customTitle="one").user().set_context("m1", "alpha").wait(hours=1).set_context("m2", "beta").request("m3", inp=1))
        agent = Log().wait(minutes=5).request("s1", inp=8)
        self.write(agent, agent="agent-a", kind="Explore")
        self.usage("collect")
        before = self.lines()
        os.unlink(path)
        self.usage("collect")
        self.assertEqual(self.lines(), before)
        self.write(agent.wait(minutes=1).request("s2", inp=8).wait(minutes=70).request("s3", inp=8), agent="agent-a", kind="Explore")
        self.usage("collect")
        after = self.lines()
        self.assertEqual(after[0], before[0])
        self.assertEqual([line for line in after if line in before], before)
        self.assertEqual([line["project"] for line in after[1:] if "agent" in line], ["alpha", "alpha", "beta"])

    def test_a_later_set_context(self):  # [8]
        log = Log().user().request("m1", inp=1)
        self.write(log)
        self.assertEqual(set(self.rows("project")), {"(none)"})
        self.write(log.set_context("m2", "alpha"))
        self.assertEqual(self.rows("project")["alpha"]["requests"], 2)

    def test_a_last_line_that_came_later(self):  # K4
        log = Log().user().request("m1", inp=1, out=1)
        self.write(log)
        self.assertEqual(self.report()["tokens"]["output"], 1)
        self.write(log.request("m1", inp=1, out=30))
        self.assertEqual((self.report()["tokens"]["output"], self.report()["requests"]), (30, 1))

    def resumed(self, **wait):
        """A session with a compaction, and the one that continues it: its log starts with a copy of the first one's."""
        log = Log().user().set_context("m1", "alpha").add(type="system", subtype="compact_boundary").request("m2", w1=1000)
        self.write(log, sid="zz-first")
        copy = Log()
        copy.lines, copy.now = list(log.lines), log.now
        return copy.wait(**wait).user().request("m3", w1=50_000)

    def test_a_resumed_session(self):  # [9]
        for name, collect_first, delete in (("both logs", False, False), ("collected before", True, False), ("first log deleted", True, True)):
            with self.subTest(name):
                shutil.rmtree(self.state, ignore_errors=True)
                second = self.resumed(hours=1)
                if collect_first:
                    self.assertEqual(self.report()["requests"], 2)
                if delete:
                    os.unlink(os.path.join(self.project, "zz-first.jsonl"))
                path = self.write(second, sid="aa-second")
                shown = self.report("--by", "session")
                os.unlink(path)
                self.assertEqual({r["session"]: (r["requests"], r["context"]["compactions"], r["context"]["median_first_request"])
                                  for r in shown["rows"]}, {"zz-first": (2, 1, 1), "aa-second": (1, 0, None)})
                self.assertEqual(shown["idle_rewrites"]["count"], 1)

    def test_resumed_without_a_request_of_its_own(self):  # K6
        self.write(Log().user().request("m1", inp=1), sid="zz-first")
        copy = self.write(Log().user().request("m1", inp=1), sid="aa-second")
        os.utime(os.path.join(self.project, "zz-first.jsonl"), (1000, 1000))
        self.write(Log().user(), sid="empty")
        self.usage("collect")
        self.assertEqual(set(self.files()), {"zz-first"})
        self.assertTrue(os.path.exists(copy))
        self.assertIn("3 sessions with logs, 0 new or changed", self.usage("collect"))
        path = os.path.join(self.folder(), "zz-first.jsonl.gz")
        os.rename(path, path + ".away")
        with open(path, "wb") as f:
            f.write(b"damaged")
        self.usage("collect")
        os.rename(path + ".away", path)
        self.usage("collect")
        self.assertEqual(set(self.files()), {"zz-first"})
        os.unlink(os.path.join(self.project, "zz-first.jsonl"))
        os.unlink(path)  # deleted on purpose: the copy takes over only when its log changes
        self.usage("collect")
        self.assertEqual(self.files(), {})
        self.write(Log().user().request("m1", inp=1).request("m2", inp=1), sid="aa-second")
        self.usage("collect")
        self.assertEqual(len(self.lines("aa-second")), 3)

    def test_resumed_while_a_subagent_works_on(self):  # K6
        second = self.resumed(hours=1)
        super().write(Log().wait(hours=5).request("s1", inp=1), "zz-first", "agent-a", "x")
        self.write(second, sid="aa-second")
        self.usage("collect")
        self.assertEqual((len(self.lines("zz-first")), len(self.lines("aa-second"))), (4, 2))

    def test_a_record_file_that_cannot_be_read_for_a_while(self):  # K4, K6
        second = self.resumed(hours=1)
        self.usage("collect")
        path = os.path.join(self.folder(), "zz-first.jsonl.gz")
        with open(path, "rb") as f:
            good = f.read()
        with open(path, "wb") as f:
            f.write(b"damaged")
        with open(os.path.join(self.project, "zz-first.jsonl"), "a", encoding="utf-8") as f:
            f.write(Log().wait(minutes=30).request("m2b", inp=1).lines[0] + "\n")
        self.write(second, sid="aa-second")
        self.assertEqual(self.report()["unread_record_files"], ["zz-first.jsonl.gz"])
        with open(path, "wb") as f:
            f.write(good)
        self.assertEqual((self.report()["requests"], len(self.lines("zz-first"))), (4, 4))
        with open(path, "wb") as f:
            f.write(b"damaged")
        self.write(second.request("m4", inp=1), sid="aa-second")
        self.usage("collect")
        os.unlink(path)  # what a user would do about it
        self.assertEqual(self.report()["requests"], 5)

    def test_a_log_that_cannot_be_opened_once(self):  # K4
        self.write(Log().user().request("m1", inp=1))
        self.write(Log().request("s1", inp=1), agent="agent-a", kind="x")
        with unittest.mock.patch.dict(os.environ, CG_EXTENSION_WORKSPACE=self.ws, XDG_STATE_HOME=self.state, CLAUDE_CONFIG_DIR=self.config):
            real = cg_usage.open_log
            for bad in ("agent-a.jsonl", SID + ".jsonl"):
                def fail(path):
                    if path.endswith(bad):
                        raise OSError(5, "Input/output error")
                    return real(path)
                with unittest.mock.patch.object(cg_usage, "open_log", fail):
                    state, _ = cg_usage.collect(cg_usage.Workspace())
                self.assertEqual(state.unread_counts(), (1, 0))
                self.assertEqual(cg_usage.collect(cg_usage.Workspace())[0].unread_counts(), (0, 0))
                self.assertEqual(len(self.lines()), 3)
                self.write(Log().user().request("m1", inp=2))

    def test_subagent_logs_left_in_another_folder(self):
        self.write(Log().request("s1", inp=1), agent="agent-a", kind="x")
        self.project = os.path.join(self.config, "projects", "-z-moved")
        os.makedirs(self.project)
        self.write(Log().user().request("m1", inp=1))
        self.assertEqual((self.report()["requests"], json.loads(self.usage("session", SID, "--json"))["requests"]), (2, 2))
        self.write(Log().request("s1", inp=500), agent="agent-a", kind="x")  # the log next to the main one is newer
        self.assertEqual((self.report()["tokens"]["input"], json.loads(self.usage("session", SID, "--json"))["tokens"]["input"]), (501, 501))

    def test_which_sessions_belong(self):  # [10]
        known, other = self.linked_worktree(os.path.join(self.home, "elsewhere")), os.path.join(self.home, "ws--other")
        os.makedirs(os.path.join(other, ".git"))
        os.makedirs(os.path.join(self.home, "ws--plain"))
        folders = {"main": self.ws, "below": self.ws + "/a/b", "worktree": known, "removed": self.home + "/ws--gone", "below-removed": self.home + "/ws--gone/a",
                   "plain": self.home + "/ws--plain"}
        others = {"other-repo": other, "below-other": other + "/a", "neighbour": self.home + "/ws2", "no-slug": self.home + "/ws--", "bad-slug": self.home + "/ws--A",
                  "above": self.home}
        for sid, folder in {**folders, **others}.items():
            self.write(Log().user().request(sid, inp=1), sid=sid, cwd=folder)
        self.assertIn("6 sessions from other folders left out", self.usage("collect"))
        self.assertEqual(set(self.files()), set(folders))
        self.assertEqual(self.report()["collected"][0]["other_sessions"], 6)

    def test_a_folder_that_cannot_be_a_path(self):
        self.write(Log().user().request("m1", inp=1))
        self.write(Log().user().request("n1", inp=1), sid="odd", cwd="/a\ud800b")
        self.settings({"worktree": {"prefix": "/x\ud800y"}})
        self.assertIn("1 session with logs", self.usage("collect"))
        self.assertEqual(set(self.files()), {SID})

    def test_odd_paths_in_git_files(self):
        self.write(Log().user().request("m1", inp=1))
        self.write(Log().user().request("n1", inp=1), sid="other", cwd=self.home + "/ws--x")
        self.write(Log().user().request("o1", inp=1), sid="cut", cwd=self.home + "/far")
        os.mkdir(self.home + "/ws--x")
        with open(self.home + "/ws--x/.git", "w", encoding="utf-8") as f:
            f.write("gitdir: /a\0b\n")
        for name, text in (("a", "/a\0b/.git\n"), ("b", self.home + "/far/\u2028x/.git\n"), ("c", "\n"), ("d", self.home + "/far/\nx/.git\n")):
            os.makedirs(os.path.join(self.ws, ".git", "worktrees", name))
            with open(os.path.join(self.ws, ".git", "worktrees", name, "gitdir"), "w", encoding="utf-8") as f:
                f.write(text)
        self.usage("collect")
        self.assertEqual(set(self.files()), {SID})  # whose checkout ws--x is can't be told

    def test_checkouts_of_other_repositories(self):  # K5
        """A folder that is still there counts only when its .git leads to the workspace's; one without a .git counts."""
        known, stale, gone, forgotten = (os.path.join(self.home, name) for name in ("known", "stale", "gone", "ws--forgotten"))
        for path in (known, stale, gone, forgotten):
            self.linked_worktree(path)
        shutil.rmtree(gone)
        shutil.rmtree(os.path.join(self.ws, ".git", "worktrees", "ws--forgotten"))  # git worktree prune
        os.unlink(os.path.join(stale, ".git"))
        os.mkdir(os.path.join(stale, ".git"))  # another repository is there now
        broken = os.path.join(self.home, "ws--broken")
        os.mkdir(broken)
        with open(os.path.join(broken, ".git"), "w", encoding="utf-8") as f:
            f.write("nonsense")
        closed = os.path.join(self.home, "ws--closed")
        os.makedirs(os.path.join(closed, ".git"))
        for folder in (known, stale, gone, forgotten, broken, closed):
            self.write(Log().user().request(folder, inp=1), sid=os.path.basename(folder), cwd=folder)
        os.chmod(closed, 0)  # whose it is can't be told
        self.addCleanup(os.chmod, closed, 0o700)
        self.usage("collect")
        self.assertEqual(set(self.files()), {"known", "gone", "ws--forgotten"})

    def test_settings_that_are_no_plain_file(self):
        self.write(Log().user().request("m1", inp=1))
        path = os.path.join(self.ws, ".cg.json")
        for make in (os.mkfifo, lambda p: os.symlink("/dev/zero", p), os.mkdir):
            os.unlink(path)
            make(path)
            self.assertEqual(self.report(CG_EXTENSION_WORKSPACE=self.ws)["requests"], 1)

    def test_times_at_the_edge(self):
        log = Log().user().request("m1", inp=1).request("m2", inp=1, timestamp=self.last_moment(0.001))
        for k, when in enumerate(("0001-01-01T10:00:00Z", "1969-12-31T23:59:59Z", "9999-12-31T00:00:00Z", self.last_moment(0.0002))):
            log.request("x{}".format(k), inp=1, timestamp=when)
        self.write(log)
        for zone in ("UTC+12", "UTC-14"):
            shown = self.report("--until", "9999-12-31", since="0001-01-01", TZ=zone)
            self.assertEqual((shown["requests"], shown["unread_record_files"], shown["collected"][0]["unread"]["lines"]), (2, [], 4))

    @staticmethod
    def last_moment(before):
        """The time this many seconds before the first one that is refused."""
        return (datetime(1970, 1, 1, tzinfo=timezone.utc) + timedelta(seconds=cg_usage.MAX_TIME) - timedelta(seconds=before)).isoformat()

    def test_a_configured_worktree_prefix(self):  # K5
        for prefix, folder in (("../trees/w", self.home + "/trees/w--x"), (self.home + "/abs/", self.home + "/abs/--x")):
            shutil.rmtree(self.state, ignore_errors=True)
            self.settings({"worktree": {"prefix": prefix}})
            self.write(Log().user().request("m1", inp=1), cwd=folder)
            self.write(Log().user().request("m2", inp=1), sid="old", cwd=self.home + "/ws--x")
            self.usage("collect")
            self.assertEqual(set(self.files()), {SID})

    def test_a_linked_worktree_uses_the_same_record(self):  # [10]
        self.write(Log().user().request("m1", inp=1))
        self.usage("collect")
        tree = self.linked_worktree(os.path.join(self.home, "ws--x"))
        below = os.path.join(self.ws, "sub")
        os.mkdir(below)
        for how in ({"cwd": tree}, {"cwd": below}, {"cwd": self.home, "CG_EXTENSION_WORKSPACE": tree}, {"cwd": self.home, "CG_WORKSPACE": tree}):
            self.assertEqual(self.report(**how)["requests"], 1)
            self.folder()  # there is only one
        for how in ({}, {"CG_WORKSPACE": "ws"}, {"CG_WORKSPACE": self.project}):
            self.assertIn("not in a Consigliere workspace", self.usage(code=1, cwd=self.home, **how))

    def test_a_workspace_below_the_top_of_its_repository(self):
        inner = os.path.join(self.ws, "inner")
        tree = self.linked_worktree(os.path.join(self.home, "ws--x"))
        for folder in (inner, os.path.join(tree, "inner")):
            os.mkdir(folder)
            shutil.copy(os.path.join(self.ws, ".cg.json"), folder)
        self.write(Log().user().request("m1", inp=1), cwd=inner)
        self.assertEqual([self.report(cwd=f)["requests"] for f in (inner, os.path.join(tree, "inner"))], [1, 1])
        self.assertTrue(os.path.basename(self.folder()).startswith("inner-"))

    def test_modes(self):  # K3
        old = os.umask(0)
        self.addCleanup(os.umask, old)
        self.write(Log().user().request("m1", inp=1))
        self.usage("collect")
        for folder in (self.state, os.path.dirname(self.folder()), self.folder()):
            self.assertEqual(stat.S_IMODE(os.stat(folder).st_mode), 0o700)
        names = os.listdir(self.folder())
        self.assertEqual(len(names), 3)  # the session, the state and the lock
        for name in names:
            self.assertEqual(stat.S_IMODE(os.stat(os.path.join(self.folder(), name)).st_mode), 0o600)

    def test_unread_logs_and_lines(self):  # [6], K8
        self.write(Log().user().request("m1", inp=1).raw("{broken"))
        closed = self.write(Log().user().request("m2", inp=1), sid="closed")
        self.write(Log().request("s1", inp=1), agent="agent-a", kind="x")
        os.chmod(closed, 0)
        readable = os.access(closed, os.R_OK)  # as root, mostly
        for _ in range(2):  # an unchanged session's count stays
            self.assertEqual(self.report()["collected"][0]["unread"], {"logs": 0 if readable else 1, "lines": 1})
        self.assertIn(", couldn't read " + ("1 line" if readable else "1 log and 1 line"), self.usage("--since", "2026-12-01"))
        if not readable:
            os.chmod(closed, 0o600)
            self.assertEqual((self.report()["requests"], self.report()["collected"][0]["unread"]["logs"]), (3, 0))
            os.chmod(closed, 0)
            for _ in range(2):  # recorded before: it keeps its requests
                self.assertEqual((self.report()["requests"], self.report()["collected"][0]["unread"]["logs"]), (3, 1))

    def test_linked_logs(self):  # [6]
        moved = os.path.join(self.config, "moved.jsonl")
        os.rename(self.write(Log().user().request("m1", inp=1)), moved)
        os.symlink(moved, os.path.join(self.project, SID + ".jsonl"))
        os.symlink(self.project, os.path.join(self.config, "projects", "-linked"))
        self.assertEqual(self.report()["requests"], 0)

    def test_two_config_folders(self):
        self.write(Log().user().request("m1", inp=1))
        self.usage("collect")
        first, self.config = self.config, os.path.join(self.home, "second")
        self.project = os.path.join(self.config, "projects", "-w")
        os.makedirs(self.project)
        self.write(Log().user().request("n1", inp=1), sid="other")
        self.assertEqual({k: r["requests"] for k, r in self.rows("config").items()}, {first: 1, self.config: 1})
        self.assertEqual({c["config"] for c in self.report()["collected"]}, {first, self.config})

    def test_a_damaged_file_stays_as_it_is(self):
        log = Log().user().request("m1", inp=1)
        self.write(log)
        self.write(Log().user().request("n1", inp=1), sid="other")
        self.usage("collect")
        path = os.path.join(self.folder(), SID + ".jsonl.gz")
        newer = gzip.compress(b'{"schema":2}\n')
        wrong = gzip.compress(gzip.decompress(self.files()[SID]).replace(b'"input":1', b'"input":"1"'))
        for damaged in (b"no gzip", self.files()[SID][:-9], newer, wrong, b""):
            with open(path, "wb") as f:
                f.write(damaged)
            self.write(log.request("m2", inp=1))
            shown = self.report()
            self.assertEqual((shown["requests"], shown["unread_record_files"]), (1, [SID + ".jsonl.gz"]))
            self.assertEqual(self.files()[SID], damaged)
        note = "note: couldn't read 1 file of the record, so new requests of its session aren't recorded: {}.jsonl.gz in {}".format(SID, self.folder())
        os.utime(path, (1000, 1000))  # an old file says nothing about the requests that couldn't be added to it
        for output in (self.usage(), self.usage("collect")):
            self.assertIn(note, output)
        self.assertEqual(self.report(since="2027-01-01")["unread_record_files"], [SID + ".jsonl.gz"])

    def test_a_damaged_state_reads_everything_again(self):
        self.write(Log().user().request("m1", inp=1))
        self.usage("collect")
        for change in ({"schema": 9}, {"sessions": [1]}, {"sessions": {SID: 5}}, {"complete": "x"}, {"attempt": 1e300}, {"others": -1}):
            self.saved_state(change)
            self.assertIn(" 1 new or changed", self.usage("collect"))

    def test_no_text(self):  # [7]
        mark = "MARKER"
        log = Log().add(type="ai-title", aiTitle=mark).add(type="agent-setting", agentSetting="reviewer").user(mark + "\nitem: https://u@example.com/o/r/issues/7")
        log.bash("m1", "echo " + mark + "; cg session set-context --area tools --project alpha", mark + "\nSession badge set: [tools/alpha] (x)")
        log.request("m2", [{"type": "text", "text": mark}, {"type": "thinking", "thinking": mark}], out=9, speed=mark).raw(mark)
        self.write(log.request("m3" + mark, inp=1).add(type="system", subtype="compact_boundary", content=mark))
        self.write(Log().user(mark).request("s1", [{"type": "text", "text": mark}], inp=1), agent="agent-a", kind="helper")
        outputs = [self.usage("collect"), self.usage("--since", "2026-12-01"), json.dumps(self.report())]
        for name in os.listdir(self.folder()):
            with open(os.path.join(self.folder(), name), "rb") as f:
                data = f.read()
            outputs.append(name + (gzip.decompress(data) if name.endswith(".gz") else data).decode())
        self.assertTrue(any("helper" in output for output in outputs))
        for output in outputs:
            self.assertNotIn(mark, output)
            self.assertNotIn("example.com", output)


class Due(Recorded):  # [11], K7
    def test_when_a_run_is_due(self):
        now, day, hour = time.time(), 86_400, 3600
        self.write(Log().user().request("m1", inp=1))
        self.assertIn("1 session with logs, 1 new or changed", self.usage("collect", "--due"))
        for complete, attempt, ran in ((now - day + 60, now - day + 60, False), (now - day - 60, now - day - 60, True), (now - 2 * day, now - hour + 60, False),
                                       (now - 2 * day, now - hour - 60, True), (None, now - hour + 60, False), (None, now - hour - 60, True),
                                       (now + 9 * day, now + 9 * day, True)):
            with self.subTest(complete=complete and complete - now, attempt=attempt - now):
                self.saved_state({"complete": complete, "attempt": attempt})
                self.assertEqual(bool(self.usage("collect", "--due")), ran)
                self.assertEqual(self.saved_state()["attempt"] == attempt, not ran)

    def test_each_config_folder(self):
        self.usage("collect")
        self.assertEqual(self.usage("collect", "--due"), "")
        second = os.path.join(self.home, "second")
        os.makedirs(os.path.join(second, "projects"))
        self.assertNotEqual(self.usage("collect", "--due", CLAUDE_CONFIG_DIR=second), "")

    def test_after_a_failed_run(self):
        os.rename(os.path.join(self.config, "projects"), os.path.join(self.config, "away"))
        self.assertIn("can't read the folder", self.usage("collect", code=1))
        self.assertIsNone(self.saved_state()["complete"])
        self.assertEqual(self.usage("collect", "--due"), "")
        self.assertIn("never completed", self.usage())
        self.saved_state({"attempt": time.time() - 3700})
        self.assertIn("can't read the folder", self.usage("collect", "--due", code=1))

    def test_the_hook(self):
        for k in range(1000):
            self.write(Log().user().request("m{}".format(k), inp=1), sid="s{}".format(k))
        programs = os.path.join(self.home, "bin")
        os.mkdir(programs)
        with open(os.path.join(programs, "cg"), "w", encoding="utf-8") as f:  # what cg does with an extension's command
            f.write("#!/bin/sh\nshift 2\nexec '{}' '{}' \"$@\"\n".format(sys.executable, PROGRAM))
        os.chmod(f.name, 0o755)
        env = dict(os.environ, CLAUDE_CONFIG_DIR=self.config, XDG_STATE_HOME=self.state, CG_EXTENSION_WORKSPACE=self.ws,
                   PATH=programs + os.pathsep + os.environ["PATH"])

        def hook(environment):
            start = time.monotonic()
            done = subprocess.run([shutil.which("bash"), HOOK], env=environment, input="{}", capture_output=True, encoding="utf-8")
            self.assertEqual((done.returncode, done.stdout, done.stderr), (0, "", ""))
            return time.monotonic() - start
        self.assertLess(min([hook(env), hook(env), hook(env)]), 0.1)  # the machine can be busy
        end = time.monotonic() + 30
        while time.monotonic() < end:
            if os.path.isdir(self.state) and any(n.startswith("collected-") for n in os.listdir(self.folder())) and self.saved_state()["complete"]:
                break
            time.sleep(0.1)
        self.assertEqual(len(self.files()), 1000)
        self.assertLess(hook(dict(env, PATH=self.project)), 5)  # without cg on the PATH


class Report(Recorded):
    def test_table(self):  # U1-U3
        log = Log().user().set_context("m1", "web-shop").wait(hours=1).request("m2", w1=125_000)
        log.request("m3", [{"type": "text", "text": "abc"}], read=300_000, out=50_000)
        self.write(log.add(type="system", subtype="compact_boundary").request("m4", inp=1))
        self.write(Log().user().request("n1", inp=9_000, out=1), sid="other")
        self.assertEqual(self.usage("--since", "2026-12-01", "--until", "2026-12-02").split("collected from")[0].splitlines(), [
            "2026-12-01 to 2026-12-02 · 2 sessions · $2.10",
            "",
            "project    cost  share  sessions  output  median first  median largest  compactions",
            "web-shop  $2.06    98%         1     49%             1            300k            1",
            "(none)    $0.04     2%         1      0%            9k              9k            0",
            "",
            "of the cost: idle rewrites 48%, short wakes 0%, context above 200k read again 1%, text output (estimated) 48%, without a project 2%",
        ])

    def test_medians(self):  # U2
        for k, (first, largest) in enumerate(((10, 100), (20, 500), (60, 60))):
            self.write(Log().user().request("a{}".format(k), inp=first).request("b{}".format(k), inp=largest), sid="s{}".format(k))
        context = self.report()["rows"][0]["context"]
        self.assertEqual((context["median_first_request"], context["median_largest_request"]), (20, 100))
        os.unlink(os.path.join(self.folder(), "s2.jsonl.gz"))
        os.unlink(os.path.join(self.project, "s2.jsonl"))  # or the next run records it again
        context = self.report()["rows"][0]["context"]
        self.assertEqual((context["median_first_request"], context["median_largest_request"]), (15, 300))

    def test_groups(self):  # U1
        log = Log().add(type="custom-title", customTitle="one").add(type="agent-setting", agentSetting="reviewer")
        self.write(log.user("item: https://example.com/o/r/issues/7").set_context("m1", "alpha", "tools").request("m2", model=HAIKU, inp=1))
        self.write(Log().user().request("n1", inp=1), sid="other")
        expected = {"project": {"alpha": 2, "(none)": 1}, "area": {"tools": 2, "(none)": 1}, "role": {"reviewer": 2, "(none)": 1},
                    "item": {"https://example.com/o/r/issues/7": 2, "(none)": 1}, "model": {OPUS: 2, HAIKU: 1}, "day": {"2026-12-01": 3},
                    "config": {self.config: 3}, "session": {SID: 2, "other": 1}}
        for by, rows in expected.items():
            self.assertEqual({k: r["requests"] for k, r in self.rows(by).items()}, rows)
        self.assertIn("\none (11111111)  ", self.usage("--since", "2026-12-01", "--by", "session"))

    def test_two_projects_in_one_session(self):  # U2
        self.write(Log().user().set_context("m1", "alpha").request("m2", inp=50).set_context("m3", "beta").request("m4", inp=7))
        rows = self.rows("project")
        self.assertEqual([(rows[p]["sessions"], rows[p]["context"]["median_first_request"], rows[p]["context"]["median_largest_request"])
                          for p in ("alpha", "beta")], [(1, 1, 50), (1, None, 7)])
        self.assertEqual(self.report()["sessions"], 1)

    def test_over_midnight(self):  # [16]
        log = Log().wait(hours=13, minutes=30).user().request("m1", inp=5).wait(minutes=60).user("<task-notification>")
        self.write(log.request("m2", w1=50_000))
        rows = self.rows("day")
        self.assertEqual(list(rows), ["2026-12-01", "2026-12-02"])
        self.assertEqual([r["context"]["median_first_request"] for r in rows.values()], [5, None])
        later = self.report(since="2026-12-02")
        self.assertEqual((later["requests"], later["idle_rewrites"]["count"], later["short_wakes"]["count"]), (1, 1, 1))
        self.assertEqual(self.report("--until", "2026-12-01")["requests"], 1)
        self.assertEqual(list(self.rows("day", TZ="UTC-2")), ["2026-12-02"])  # local days

    def test_days(self):
        def period(*args):
            shown = json.loads(self.usage("--json", *args))
            return shown["since"], shown["until"]
        today = datetime.now(timezone.utc).date()
        self.assertEqual(period(), (str(today - timedelta(days=6)), str(today)))
        self.assertEqual(period("--until", "2026-03-03"), ("2026-02-25", "2026-03-03"))
        self.assertEqual(period("--since", "9999-01-01"), ("9999-01-01",) * 2)
        self.assertEqual(period("--until", "0001-01-02"), ("0001-01-01", "0001-01-02"))
        self.assertIn("--since is after --until", self.usage("--since", "2026-03-04", "--until", "2026-03-03", code=1))
        for bad in ("2026-02-30", "20260203", "tomorrow"):
            self.assertIn("not a date like", self.usage("--since", bad, code=2))

    def test_a_changed_price(self):  # [13]
        self.write(Log().user().request("m1", out=1_000_000).request("m2", out=1_000_000, speed="fast").request("m3", model=HAIKU, read=100_001))
        self.assertAlmostEqual(self.report()["cost"], 60.00500005)
        with unittest.mock.patch.dict(os.environ, CG_EXTENSION_WORKSPACE=self.ws, XDG_STATE_HOME=self.state):
            _, requests, _ = cg_usage.stored_requests(cg_usage.Workspace(), datetime(2026, 12, 1).date(), datetime(2026, 12, 2).date())
        with unittest.mock.patch.dict(cg_usage.PRICES, {OPUS: cg_usage._prices(4000, 200, 30000, fast=True)}):
            self.assertAlmostEqual(cg_usage.figures(requests)["cost"]["total"] / cg_usage.DOLLAR, 90.00500005)

    def test_files_before_the_period_are_not_read_in_full(self):
        self.write(Log().user().request("m1", inp=1).request("m2", inp=1).request("m3", inp=1))
        self.usage("collect")
        day = datetime(2026, 12, 1).date()
        with unittest.mock.patch.dict(os.environ, CG_EXTENSION_WORKSPACE=self.ws, XDG_STATE_HOME=self.state), \
                unittest.mock.patch.object(cg_usage, "check_line", wraps=cg_usage.check_line) as check:
            self.assertEqual(cg_usage.stored_requests(cg_usage.Workspace(), day + timedelta(days=2), day + timedelta(days=9))[1:], ([], []))
            self.assertEqual(check.call_count, 1)
            self.assertEqual(len(cg_usage.stored_requests(cg_usage.Workspace(), day - timedelta(days=9), day + timedelta(days=1))[1]), 3)

    def test_a_null_in_a_stored_line(self):
        self.write(Log().user("<task-notification>x").request("m1", out=5))
        self.usage("collect")
        head, line = self.lines()
        line.update(input=None, turn_requests=None)
        with open(os.path.join(self.folder(), SID + ".jsonl.gz"), "wb") as f:
            f.write(gzip.compress((json.dumps(head) + "\n" + json.dumps(line) + "\n").encode()))
        self.assertEqual(self.report()["requests"], 1)

    def test_a_null_or_half_a_pair_in_a_stored_line(self):
        self.write(Log().user().set_context("m1", "alpha"))
        self.usage("collect")
        head, line = self.lines()
        path = os.path.join(self.folder(), SID + ".jsonl.gz")
        bare = {key: value for key, value in line.items() if key not in ("project", "area")}
        for names, good in (({"project": "alpha", "area": "tools"}, True), ({}, True), ({"project": "alpha"}, False), ({"area": "tools"}, False),
                            ({"project": None, "area": "tools"}, False), ({"project": "alpha", "area": None}, False),
                            ({"project": None, "area": None}, False), ({"agent": "Explore"}, True),
                            *(({key: None}, False) for key in ("agent", "speed", "undivided", "first", "after_compaction", "wake", "gap", "turn"))):
            with self.subTest(names=names):
                with open(path, "wb") as f:
                    f.write(gzip.compress("".join(json.dumps(x) + "\n" for x in (head, {**bare, **names})).encode()))
                if good:
                    self.assertEqual(list(cg_usage.read_record(path)[1]), [line["id"]])
                else:
                    self.assertRaises(cg_usage.Unreadable, cg_usage.read_record, path)
                    self.assertEqual(self.report()["unread_record_files"], [SID + ".jsonl.gz"])

    def test_no_price(self):  # P3
        self.write(Log().user().request("m1", model="claude-next-9", inp=1200))
        shown = self.usage("--since", "2026-12-01")
        self.assertIn(" · no price\n", shown)
        self.assertIn("note: claude-next-9 isn't in the price table", shown)
        shown = self.report()
        self.assertEqual((shown["cost"], shown["rows"][0]["cost"], shown["without_project"]["cost"]), (None, None, None))

    def test_a_record_that_cannot_be_written(self):  # [12]
        self.write(Log().user().request("m1", inp=1))
        self.usage("collect")
        folder = self.folder()
        self.write(Log().user().request("n1", inp=1), sid="other")
        os.chmod(folder, 0o500)
        self.addCleanup(os.chmod, folder, 0o700)
        if os.access(folder, os.W_OK):
            self.skipTest("this user can write everywhere")
        shown = self.usage("--since", "2026-12-01")
        self.assertIn("1 session ·", shown)
        self.assertIn("note: this is what the record held before, because it couldn't be brought up to date: can't write the record in", shown)
        self.assertIn("can't write", self.report()["not_up_to_date"])
        self.assertIn("can't write the record in", self.usage("collect", code=1))
        os.chmod(self.home, 0o500)
        self.addCleanup(os.chmod, self.home, 0o700)
        self.assertIn("no requests", self.usage(XDG_STATE_HOME=os.path.join(self.home, "new")))

    def test_while_another_run_works(self):  # K4, U4
        self.write(Log().user().request("m1", inp=1))
        self.usage("collect")
        before = self.saved_state()
        self.write(Log().user().request("n1", inp=1), sid="other")
        with open(os.path.join(self.folder(), "lock"), "r+b") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            self.assertIn("another collection is running, so this one did nothing", self.usage("collect"))
            shown = self.report()
            self.assertEqual((shown["requests"], shown["not_up_to_date"]), (1, "another collection is running"))
            self.assertEqual(self.saved_state(), before)
        self.assertEqual((self.report()["requests"], self.report()["not_up_to_date"]), (2, None))

    def test_characters_in_names(self):  # U6
        self.write(Log().add(type="custom-title", customTitle="a\x1b[31m\u202eb").user().request("m1", inp=1))
        self.usage("collect")
        path = os.path.join(self.folder(), SID + ".jsonl.gz")
        data = gzip.decompress(self.files()[SID])
        with open(path, "wb") as f:  # as if an earlier version had kept them
            f.write(gzip.compress(data.replace(b"a?[31m", b"a\\u001b[31m")))
        self.assertIn("\na?[31m?b (11111111)", self.usage("--since", "2026-12-01", "--by", "session"))
        self.assertEqual(self.report("--by", "session")["rows"][0]["name"], "a?[31m?b")

    def test_long_names_in_the_table(self):
        self.write(Log().add(type="custom-title", customTitle="n" * 150).user().request("m1", inp=1))
        rows = self.usage("--since", "2026-12-01", "--by", "session").splitlines()[2:4]
        self.assertEqual(len(rows[0]), len(rows[1]))
        self.assertIn("n" * 79 + "… (11111111)", rows[1])

    def test_commands(self):
        self.assertIn("unknown command nope?", self.usage("nope\x1b", code=2))
        self.assertIn("cg usage session", self.usage("--help"))
        self.assertIn("--due", self.usage("collect", "--help"))
        self.assertIn("invalid choice", self.usage("--by", "colour", code=2))


if __name__ == "__main__":
    unittest.main()
