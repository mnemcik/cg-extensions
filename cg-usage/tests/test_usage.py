"""Tests for bin/cg-usage. The numbers in brackets are the acceptance criteria
of specs/gh-97-usage-record/spec.md."""
import importlib.machinery
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
import unittest.mock
from datetime import datetime, timedelta, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
PROGRAM = os.path.join(HERE, "..", "bin", "cg-usage")
SID = "11111111-2222-3333-4444-555555555555"
OPUS, HAIKU = "claude-opus-5-6", "claude-haiku-5-5"

loader = importlib.machinery.SourceFileLoader("cg_usage", PROGRAM)
cg_usage = importlib.util.module_from_spec(importlib.util.spec_from_loader("cg_usage", loader))
loader.exec_module(cg_usage)


class Log:
    """A made-up log. Its clock starts at 10:00 and moves only when told to, and one second with each request."""

    def __init__(self):
        self.lines, self.now, self.count = [], datetime(2026, 12, 1, 10, tzinfo=timezone.utc), 0

    def wait(self, **by):
        self.now += timedelta(**by)
        return self

    def add(self, **entry):
        self.count += 1
        entry.setdefault("uuid", "u{}-{}".format(id(self), self.count))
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


if __name__ == "__main__":
    unittest.main()
