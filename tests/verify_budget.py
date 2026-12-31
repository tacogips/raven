"""Exercise Raven's timing policy with live, reproducible child CPU and wall times."""

from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import sys
import tempfile

from project_verify import FAKE, ROOT, RAVEN, Lab, calls, files, model, mutant_tree, odin, require, shown

sys.path.insert(0, str(ROOT / "scripts"))
from fault_controls import Anchor, gate

LABEL = "model specs/a.qnt"
TIME = {"limit": 2}
ALLOW = {"limit": 2, "parts": {LABEL: {"limit": 60, "reason": "Timing fixture."}}}
CONSUME = r"""
if name == "quint" and args[:1] == ["run"]:
    mode, seconds, status = cfg.get("timings", {}).get(args[1], ["sleep", 0, 0])
    burn = 'import time\nend = time.process_time() + %s\nwhile time.process_time() < end: pass'
    if mode == "sleep":
        time.sleep(seconds)
    elif mode == "cpu":
        exec(burn % seconds)
    else:
        import subprocess
        subprocess.run([sys.executable, "-I", "-c", burn % seconds], check=True, timeout=1800)
    if status:
        sys.exit(status)
"""


class Mismatch(AssertionError):
    """A verdict differed after Raven and its fixture both ran."""


def expect(condition, result):
    if not condition:
        raise Mismatch(shown(result))


class Case:
    def __init__(self, root, binary=RAVEN):
        root.mkdir()
        self.lab = Lab(root, binary)
        self.project = self.lab.project("budget")
        self.lab.env["RAVEN_VERIFY_FRESH"] = "0"
        self.lab.env["RAVEN_VERIFY_SLOTS"] = "1"
        (self.lab.fakes / "quint").write_text(
            f"#!{self.lab.tools['python']} -I\n" + FAKE.replace('if name == "odin":', CONSUME + '\nif name == "odin":'))
        files(self.project, {"specs/a.qnt": model("a")})

    def config(self, time):
        config = {"version": 1}
        if time is not None:
            config["time"] = time
        files(self.project, {"raven.json": json.dumps(config)})

    def run(self, *, first=("cpu", 5, 0), second=None, args=()):
        timings = {"specs/a.qnt": first}
        if second is not None:
            timings["specs/b.qnt"] = second
        result = self.lab.fake_run(["verify", *args], self.project, {"timings": timings})
        print(f"exit {result.returncode} {' '.join(args)}\n{result.stdout}{result.stderr}", end="", flush=True)
        return result

    def ran(self):
        return any(entry["args"][:1] == ["run"] for entry in calls(self.project, "quint"))


def slow(case, **kwargs):
    result = case.run(**kwargs)
    expect(result.returncode == 1 and case.ran() and
           re.search(rf"^slow {LABEL}: ran [\d.]+ s, processor [\d.]+ s, limit 2 s$", result.stdout, re.M)
           and "make it smaller or split it" in result.stdout, result)
    return result


def run_case(number, directory, binary=RAVEN):
    case = Case(directory, binary)
    case.config(TIME)
    if number == 1:
        slow(case)
    elif number == 2:
        result = slow(case)
        suggestion = next(line.strip() for line in result.stdout.splitlines() if line.strip().startswith('{"version"'))
        time = json.loads(suggestion)["time"]
        expect(2 < time["parts"][LABEL]["limit"] and bool(time["parts"][LABEL]["reason"]), result)
        time["limit"] = 2
        case.config(time)
        result = case.run()
        expect(result.returncode == 0 and f"allowed {LABEL}" in result.stdout, result)
    elif number == 3:
        result = case.run(first=("sleep", 5, 0))
        expect(result.returncode == 0 and f"waited {LABEL}" in result.stdout, result)
    elif number == 4:
        files(case.project, {"specs/b.qnt": model("b")})
        case.config(ALLOW)
        result = case.run(first=("sleep", 5, 0), second=("sleep", 0.1, 0), args=("--jobs", "2"))
        expect(result.returncode == 0 and "waiting for one of 1 verification slots" in result.stderr and
               result.stdout.index("ok      model specs/a.qnt") < result.stdout.index("ok      model specs/b.qnt") and
               not re.search(r"^(waited|slow|allowed|stale) model specs/b.qnt", result.stdout, re.M), result)
    elif number == 5:
        slow(case)
        slow(case)
    elif number in (6, 7):
        case.config(ALLOW)
        result = case.run()
        expect(result.returncode == 0 and case.ran() and f"allowed {LABEL}" in result.stdout, result)
        case.config(TIME)
        if number == 7:
            slow(case, args=("--fresh",))
            slow(case)
        else:
            result = case.run()
            expect(result.returncode == 0 and not case.ran() and f"reused  {LABEL}" in result.stdout and
                   not re.search(r"^(waited|slow|allowed|stale) ", result.stdout, re.M), result)
    elif number == 8:
        case.config(ALLOW)
        result = case.run(first=("cpu", 0.2, 0))
        expect(result.returncode == 0 and f"stale {LABEL}" in result.stdout, result)
    elif number == 9:
        case.config(None)
        result = case.run()
        expect(result.returncode == 0 and f"slow {LABEL}" in result.stdout, result)
    elif number == 10:
        result = slow(case, first=("cpu", 5, 1))
        expect(result.stdout.count(f"failed {LABEL}:") == 1 and "1 failed" in result.stdout, result)
    elif number == 11:
        for time, place in (
            ({"parts": {LABEL: {"limit": 600, "reason": " "}}}, f"time.parts.{LABEL}"),
            ({"parts": {LABEL: {"limit": 600}}}, f"time.parts.{LABEL}"),
            *[({"limit": value}, "time.limit") for value in (0, 301, "2")],
            ({"limit": 2, "parts": {LABEL: {"limit": 2, "reason": "small"}}}, f"time.parts.{LABEL}"),
            ({"extra": True}, "time"),
            ({"parts": {"model specs/missing.qnt": {"limit": 600, "reason": "other"}}},
             "time.parts.model specs/missing.qnt"),
        ):
            case.config(time)
            result = case.run(args=("--list",))
            expect(result.returncode == 2 and place in result.stderr and not case.ran(), result)
    elif number == 12:
        case.config({"parts": {"model specs/other.qnt": {"limit": 600, "reason": "other selection"}}})
        result = case.run(first=("sleep", 0, 0), args=("specs/a.qnt",))
        expect(result.returncode == 0 and case.ran(), result)
    elif number == 13:
        slow(case, first=("grandchild", 5, 0))
    print(f"B{number}: passed", flush=True)


CONTROLS = (
    (3, "formal/budget.odin", "used := min(wall_ms, cpu_ms)", "used := wall_ms"),
    (5, "cli/verify_reuse.odin", "if slow || !rule.may_store(outcome, before, before)",
     "if !rule.may_store(outcome, before, before)"),
    (7, "cli/verify_reuse.odin", "if slow || outcome != .Passed {", "if outcome != .Passed {"),
    (11, "cli/verify_config.odin", 'if strings.trim_space(entry.reason) == ""', 'if false'),
    (4, "cli/verify_run_posix.odin", "start = time.tick_now(), log =", "start = r.schedule_start, log ="),
    (9, "cli/verify_budget.odin", "return budget.enforced && slow > 0", "return slow > 0"),
)


def build(lab, tree, binary):
    flags = ["-vet", "-define:RAVEN_TEST_TIME_LIMIT=2"]
    checked = odin(lab, ["check", "cli", *flags], tree)
    require(checked.returncode == 0, shown(checked))
    built = odin(lab, ["build", "cli", *flags, "-o:none", f"-out:{binary}"], tree)
    require(built.returncode == 0, shown(built))


def control(root, index, edit):
    number, path, old, new = edit
    home = root / f"K{index}"
    home.mkdir()
    lab = Lab(home)
    tree = mutant_tree(lab, f"K{index}", path, old, new)
    if index == 5:
        file = tree / path
        text = file.read_text()
        text = text.replace("Run :: struct {", "Run :: struct {\n\tschedule_start: time.Tick,")
        text = text.replace("r := Run {", "r := Run {\n\t\tschedule_start = time.tick_now(),")
        file.write_text(text)
    binary = home / "raven"
    build(lab, tree, binary)
    try:
        run_case(number, home / "rejection", binary)
    except Mismatch:
        print(f"K{index}: rejected by B{number}", flush=True)
        return
    raise AssertionError(f"K{index}: B{number} accepted the mutant")


def main():
    workers = max(1, min(2, int(os.environ.get("MISE_JOBS", "2"))))
    with tempfile.TemporaryDirectory(prefix="verify-budget.", dir=ROOT / ".raven") as directory:
        root = Path(directory)
        lab = Lab(root)
        compatibility = root / "raven-limit-two"
        limit_anchor = "TIME_LIMIT_SECONDS ::"
        tree = mutant_tree(lab, "compatibility", "formal/budget.odin", limit_anchor, limit_anchor)
        build(lab, tree, compatibility)
        with ThreadPoolExecutor(workers) as pool:
            pending = [pool.submit(run_case, n, root / f"B{n}", compatibility if n == 9 else RAVEN)
                       for n in range(1, 14)]
            for job in pending:
                job.result()
        anchors = [Anchor(f"K{i}", path, old) for i, (_, path, old, _) in enumerate(CONTROLS, 1)]
        gate("test:verify-budget", 13, anchors,
             lambda: [control(root, i, edit) for i, edit in enumerate(CONTROLS, 1)], root=ROOT)


if __name__ == "__main__":
    main()
